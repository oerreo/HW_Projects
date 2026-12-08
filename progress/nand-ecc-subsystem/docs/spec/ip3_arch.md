# IP3 마이크로아키텍처: QC-LDPC dual-diagonal encoder `ldpc_enc` (N4-10)

상태: **구현 완료, G4 통과** (2026-12-04, N4-10). 이 문서가 IP3의 구조, 포트, latency, 레지스터 맵, DDR 형식의 원본이다. 모듈 목록은 `hierarchy.md` 6.2.

- 근거: `code.md` 2.3(parity 구조), `numeric.md` 6절(encoder 식), `scope.md` 4.1, 4.7, 5.1(IP3, FER loop), `ip1_arch.md` 8절(CSR 틀, DDR 형식, 호출 규칙).
- golden: `model/src/enc.c` `enc_qc` (DPI `gd_encode`). 검사 보조: `gd_syndrome`(펼친 H의 edge 목록으로 계산, encoder의 회전 구현과 독립), `gd_pack_bits`, `gd_hash`.
- 표기: **[계산]** 식이나 스크립트로 구한 값, **[측정]** Questa 시뮬레이션에서 잰 값, **[추정]** 가정이 들어간 값(합성 수치 아님).

## 1. 요약

| 항목 | 값 |
|---|---|
| 기능 | 정보 K bit → codeword N bit `[u | p0 | p1 .. p_{MB-1}]` (m128: 8,192 → 9,216) |
| 구현 | RTL 전부(손으로 작성). 회전은 IP1의 `cyc_shift` 재사용. ROM 생성기 변경 없음(생성 package의 `SHIFT` 표만 씀) |
| 계층 | L1 `enc_acc`(λ 누적 + parity 망) → L2 `ldpc_enc_core`(64 bit valid/ready stream) → L3 `ldpc_enc_csr` + `ldpc_enc_top`(AXI-Lite CSR + AXI master, DDR batch) |
| stream core 주기 | `KB·G + RG + NPB` cycle/codeword [계산, 측정과 일치]: m128 146(RG 2) / 145(RG 1), s32 69, t8 10 |
| DDR batch | codeword당 write 1 명령. 연속 codeword 간격은 core 주기와 같음 [측정] |
| 자원 [추정] | m128 core 약 4.1k LUT(RG 2) / 6.2k LUT(RG 1), FF 약 1.4k, BRAM 0, DSP 0 (5절) |
| code 교체 | `ldpc_code_pkg` 파일 하나로 m128 / s32 / t8. dual-diagonal 구조는 elaboration에서 검사 |

## 2. 연산 (`code.md` 2.3, `numeric.md` 6절)

- `λ_r = Σ_c P^{S[r][c]} u_c` (c = 0..NI−1, NI = NB − MB, `(P^s x)[i] = x[(i + s) mod Z]`, S = −1은 영블록).
- `p0 = Σ_r λ_r`, `p1 = λ_0 + P^{S[0][NI]} p0`, `p_{k+1} = p_k + λ_k + [S[k][NI] ≥ 0] P^{S[k][NI]} p0` (k = 1..MB−2). 마지막 행은 자동으로 만족한다.
- golden `enc_qc`와 같은 식이다. golden은 S[0][NI] ≥ 0을 가정하고(음수면 C에서 음의 index), RTL은 이 가정을 elaboration 검사로 만든다(3.1).
- 세 code 모두 p0 열은 행 (0, j, MB−1)에 shift (1, 0, 1)이다(m128/s32 j = 4, t8 j = 2) [계산, 표 파일].

## 3. 구조

### 3.1 `enc_acc` (L1, `rtl/l1/enc_acc.sv`)
- 정보 열 하나(Z bit)를 받으면 그 열을 가진 행의 λ를 갱신한다: `λ_r ← (c == 0 ? 0 : λ_r) ⊕ (S[r][c] ≥ 0 ? P^{S[r][c]} u_c : 0)`. 열 0이 λ를 덮어쓰므로 clear cycle과 λ의 reset이 없다(datapath 규칙).
- shifter: `cyc_shift`(N = Z, W = 1, PIPE 0) **NR = MB / RG개**. 행을 RG개 group(group g = 행 g·NR .. g·NR + NR − 1)으로 나눠 한 cycle에 한 group을 갱신한다. shifter k는 행 g·NR + k를 맡고 shift는 `SHIFT[g·NR + k][c]`(생성 package의 표를 열 번호로 읽는 LUT ROM).
- **RG(row group)를 둔 이유**: Z = 128에서는 열 하나가 64 bit beat 2개로 들어오므로 열 간격이 최소 2 cycle이다. RG = 2면 shifter가 절반(8 → 4)이고 처리량 손실은 codeword당 1 cycle뿐이다(4.3). Z < 128은 열이 매 cycle 올 수 있어 RG = 1.
- parity 망(조합, λ 레지스터에서): p0는 MB개 λ의 XOR, p_k는 2절의 사슬. p0에 곱하는 `P^{S[k][NI]}`는 상수 회전이라 배선이다(shifter 없음).
- 호출 규칙: `col_c_i`, `col_i`는 `col_v_i`부터 RG cycle 유지, `col_v_i`는 RG cycle에 한 번 이하(어기면 시뮬레이션 `ENC_RATE`).
- 출력: `p_o[MB·Z] = {p_{MB−1}, .., p1, p0}`, `last_o` = 열 NI−1의 마지막 group을 갱신하는 cycle. `p_o`는 그 다음 cycle부터 다음 열 0까지 codeword parity다. `LATENCY = RG`.
- elaboration 검사: MB ≥ 2, NB > MB, Z는 2의 거듭제곱, RG | MB, dual-diagonal(열 NI+k는 행 k−1, k에 shift 0, 나머지 −1), S[0][NI] ≥ 0, p0 열의 합 = I(shift 0이 홀수 번, 다른 shift는 짝수 번).
- 시뮬레이션 검사 `ENC_LASTROW`: `last_o` 다음 cycle에 마지막 base 행 `λ_{MB−1} + P^{S[MB−1][NI]} p0 + p_{MB−1}`이 0이 아니면 오류(구조 검사를 통과한 표에서는 생기지 않음, parity 망 보호용).

### 3.2 `ldpc_enc_core` (L2, `rtl/l2/ldpc_enc_core.sv`)
- **stream 인터페이스** (FER loop에서 그대로 재사용, AXI 없음):

| 포트 | 방향 | 의미 |
|---|---|---|
| `in_valid_i`, `in_ready_o`, `in_data_i[64]` | in | 정보 beat. codeword당 KB = K/64개, bit j = beat j/64의 bit j%64 |
| `out_valid_o`, `out_ready_i`, `out_data_o[64]`, `out_last_o` | out | codeword beat. codeword당 NOB = KB + NPB개(NPB = ⌈MB·Z/64⌉). 정보 beat KB개는 입력 beat를 그대로 통과, 이어서 parity beat NPB개(codeword 밖 bit는 0). `out_last_o` = codeword의 마지막 beat |
| parameter `OFD`(2) | | 출력 FIFO 깊이(≥ 2: 1 beat/cycle) |
| parameter `RG` | | `enc_acc` row group. 기본 Z ≥ 128이면 Z/64(MB를 나눌 때), 아니면 1. 허용: 1 또는 RG ≤ Z/64이고 RG | MB |

- framing 신호가 없다: core가 KB beat마다 codeword를 센다. 호출자가 codeword 중간에서 멈추면 core는 나머지를 기다린다(중단 없음, reset으로 풂).
- 열 조립: Z ≥ 64는 열 = Z/64 beat(앞 beat는 staging 레지스터, 마지막 beat와 함께 열 레지스터로). Z < 64는 beat 하나에 G = 64/Z 열: 열 0은 beat와 함께, 열 1..G−1은 beat 레지스터에서 다음 G−1 cycle에(beat당 G cycle). 열 레지스터는 다음 열까지(≥ Z/64 cycle) 유지되어 `enc_acc`의 RG cycle 규칙을 만족한다.
- 상태: IN(정보 beat 받기, 받은 beat는 같은 cycle에 출력 FIFO로) → KB번째 beat 뒤 WAIT(`enc_acc` `last_o`까지) → PAR(parity beat NPB개를 FIFO로, beat b = `p_o[64b +: 64]`) → IN. PAR 동안 다음 codeword의 입력은 받지 않는다(출력 순서 보존, λ 유지).
- `in_ready_o` = IN && FIFO 빈 자리 && (Z < 64: 이전 beat의 열이 남지 않음). 등록된 상태에서만 나오므로 입력 쪽으로 조합 경로가 없다. 출력은 `sync_fifo`(FWFT)라 출력 쪽도 등록된 값이다.
- reset: 제어(상태, 계수기, valid, FIFO pointer)만. staging, beat, 열 레지스터와 λ는 enable로만.

### 3.3 `ldpc_enc_csr`, `ldpc_enc_top` (L3)
- top = `axil_slave` + `ldpc_enc_csr` + `axi_rd_eng` + `ldpc_enc_core` + `axi_wr_eng`(셋 다 IP1과 같은 파일, 수정 없음)와 call 제어만.
- call 제어: start(v)에서 read 명령 하나(IN_ADDR, IS·NCW byte)와 write 명령을 v + 1부터 낸다. write 명령은 codeword마다 하나(OUT_ADDR + OS·k, OB byte)이고 engine이 앞 명령의 burst를 다 내면 다음 명령을 받는다. 종료 e = NCW번째 write engine `done_o`(그 codeword의 마지막 B).
- codeword마다 write 명령을 따로 두는 이유: t8처럼 OS ≠ OB일 때 stride padding byte(OB..OS−1)를 쓰지 않기 위함(IP1 `out_pack`과 같은 규칙). m128/s32는 OS = OB.
- engine 설정 `cfg_burst_i`/`cfg_outs_i` = 0(MAX_BURST 16, OUTS 4). descriptor 검사가 engine이 거절할 명령을 막는다(시뮬레이션 `TOP_ENGCMD`). 시뮬레이션 `TOP_LAST`: core `out_last_o`가 write 명령의 마지막 beat와 어긋나면 오류.

## 4. latency와 cycle

### 4.1 기호
KB = K/64, NPB = ⌈MB·Z/64⌉, NOB = KB + NPB = ⌈N/64⌉, G = 64/Z (Z < 64) 또는 1, RG(3.2).

| code | K | N | Z | KB | NPB | NOB | G | RG | IS(B) | OB(B) | OS(B) |
|---|---|---|---|---|---|---|---|---|---|---|---|
| m128 | 8,192 | 9,216 | 128 | 128 | 16 | 144 | 1 | 2 | 1,024 | 1,152 | 1,152 |
| s32 | 2,048 | 2,304 | 32 | 32 | 4 | 36 | 2 | 1 | 256 | 288 | 288 |
| t8 | 64 | 96 | 8 | 1 | 1 | 2 | 8 | 1 | 8 | 12 | 16 |

### 4.2 core latency
- 입력 beat → 출력 beat: 1 cycle(FIFO 한 단) [측정, `+MEAS`, 3 code].
- 마지막 정보 beat → 첫 parity beat의 FIFO 입력: Z ≥ 64는 RG + 1 cycle, Z < 64는 G + 1 cycle(마지막 열을 꺼내는 시간 포함) [RTL에서 유도].

### 4.3 core 주기 [계산, 측정과 일치]
입력 valid와 출력 ready가 항상 1일 때 codeword 시작 간격 = **`KB·G + RG + NPB`**.
- 정보 beat KB·G cycle(Z < 64는 beat당 G cycle), 마지막 열의 group 갱신 RG cycle(WAIT 포함), parity beat NPB cycle. 다음 codeword의 첫 beat는 마지막 parity beat 다음 cycle.
- m128 128 + 2 + 16 = 146 (RG 1: 145), s32 64 + 1 + 4 = 69, t8 8 + 1 + 1 = 10.
- 측정: core TB `+MEAS`(64 codeword, PIN = POUT = 100)에서 모든 간격이 식과 같음(m128 RG 2/RG 1, s32, t8) [측정, 5.3절 실행].
- 하한과의 차이: 출력 beat 수가 NOB = KB + NPB라 1 beat/cycle 출력의 하한은 NOB이다. m128에서 식은 하한(144)보다 2 cycle 많다(1.4%).

### 4.4 DDR batch (top) [측정, AXI 지연 1, stall 없음, top TB `+MEAS`]
| code | NCW 1 CYCLES | NCW 64 CYCLES | codeword 완료 간격(NCW 64) |
|---|---|---|---|
| m128 (RG 2, 기본) | 174 | 9,372 | 146.00 |
| m128 (RG 1) | 173 | 9,308 | 145.00 |
| s32 | 95 | 4,442 | 68.98 |
| t8 | 24 | 654 | 10.00 |

- 연속 구간의 간격은 core 주기(4.3)와 같다(s32의 평균 68.98은 (63·69 − 1)/63, 즉 63개 간격 중 하나가 1 cycle 짧다는 뜻이다 [평균에서 역산. 개별 간격은 출력하지 않음. write 완료 시점은 B 응답 지연에 따라 흔들릴 수 있음]). 고정 부분(CYCLES − NCW·주기) m128 28, s32 26, t8 14 cycle(검사 2 + read 명령과 첫 beat 지연 + 마지막 write의 B) [측정].
- 100 MHz 환산 [계산]: m128 RG 2는 1.46 µs/codeword, 정보 5.6 Gbps. read(1,024 B)와 write(1,152 B)가 HP 포트 하나의 읽기/쓰기 채널을 따로 쓰므로 AXI 쪽 한계(write 144 beat)와 거의 같다. 실제 HP 포트의 지연과 대역은 보드에서 확인할 것(미확인).
- FER loop에서는 decoder(276·N + 40 cycle/codeword, `ip1_arch.md` 6.5)가 훨씬 느려 encoder는 병목이 아니다 [계산].

## 5. 자원 (구조에서 센 값. 합성 수치 아님)

### 5.1 구조 계수 [계산, `model/code/qc_*.txt`와 RTL 구조]
| 항목 | m128 RG 2 | m128 RG 1 | s32 | t8 |
|---|---|---|---|---|
| shifter 수 × (Z bit, log2 Z 단) | 4 × 128 × 7 | 8 × 128 × 7 | 8 × 32 × 5 | 4 × 8 × 3 |
| shifter mux2 | 3,584 | 7,168 | 1,280 | 96 |
| λ 레지스터 FF | 1,024 | 1,024 | 256 | 32 |
| parity 망 XOR2 (p0 트리 + 사슬) | 896 + 1,024 | 같음 | 224 + 256 | 24 + 32 |
| parity beat 선택 | 64 × 16:1 | 같음 | 64 × 4:1 | 없음(1 beat) |
| 그 밖의 FF | 열 128 + staging 64 + 출력 FIFO 2 × 65 + 제어 약 25 | 같음 | 열 32 + beat 64 + FIFO 130 + 제어 | 비슷 |

### 5.2 LUT [추정]
- shifter: LUT6 하나가 mux4(2단)를 맡는다고 보면 bit당 ⌈7/2⌉ = 4 LUT → m128 RG 2 약 2,048, RG 1 약 4,096.
- λ 갱신(clear, enable, XOR)은 bit당 약 1 LUT → 1,024. parity XOR 1,920개는 LUT6당 XOR 3~5개로 약 400~650. beat 선택 64 × 16:1 약 320. 제어와 FIFO 약 150.
- 합 m128 core: **RG 2 약 4.0k~4.2k, RG 1 약 6.0k~6.3k LUT** [추정]. FF 약 1.4k(5.1의 합) [계산]. BRAM 0, DSP 0.
- top 추가분(`axil_slave`, CSR, engine 2개): IP1과 같은 engine 파일이라 같은 크기(IP1 쪽 수치도 아직 합성 전) [추정, 미확인].
- `scope.md` 4.7의 이전 추정(약 2k LUT)은 shifter 4개만 센 값이다. RG 2 구성이 shifter 수로는 그 추정과 같다.
- 더 줄이는 선택(구현 안 함): parity를 beat 단위로 순차 계산(beat 선택 mux와 parity 망 일부 제거), RG = 4(shifter 2개, 주기 +2 cycle이나 열 간격 2 cycle을 넘어 처리량이 떨어짐: 지금 RTL은 RG ≤ Z/64만 허용). 합성 리포트를 받은 뒤 판단.

## 6. 레지스터와 DDR (IP1과 같은 틀, `ip1_arch.md` 8절)

### 6.1 레지스터 맵 (AXI4-Lite, 32 bit)
| offset | 이름 | 접근 | reset | 내용 |
|---|---|---|---|---|
| 0x00 | ID | R | 0x4C450001 | [31:16] 0x4C45("LE"), [15:0] 버전 1 |
| 0x04 | CONFIG | R | | [7:0] FCLK_MHZ, [23:20] log2 Z |
| 0x08 | CTRL | W | | bit0 start, [7:4] op(1 = ENCODE, DDR batch. 그 밖은 BAD_OP). 읽으면 0 |
| 0x0C | STATUS | R | 0 | bit0 busy, bit1 done_sticky, bit2 err_any |
| 0x10 | ERR | R/W1C | 0 | bit0 START_BUSY, bit1 BAD_OP, bit2 BAD_DESC, bit3 MISALIGN, bit4 RD_RESP, bit5 WR_RESP |
| 0x14 | CYCLES | R | 0 | 마지막 call의 cycle 수 [31:0] (= e − s) |
| 0x18 | RD_STALL | R | 0 | core가 정보 beat를 받을 수 있는데 read engine에 beat가 없던 cycle(call의 정보 beat를 다 받기 전까지) |
| 0x1C | WR_STALL | R | 0 | core의 codeword beat가 write engine을 기다린 cycle |
| 0x20 | OPS | R | 0 | 끝난 call 수 |
| 0x24 | CODE_ID | R | | [7:0] MB, [15:8] NB |
| 0x28 | CODE_HASH | R | | shift 표의 FNV-1a 32(IP1과 같은 값: ARM이 두 IP가 같은 code인지 확인) |
| 0x2C | CYCLES_HI | R | 0 | CYCLES [63:32] |
| 0x40 | IN_ADDR | RW | 0 | 정보 image 시작(8 B 정렬) |
| 0x44 | OUT_ADDR | RW | 0 | codeword image 시작(8 B 정렬) |
| 0x4C | NCW | RW | 0 | 32 bit 그대로 저장. 유효 1..65535 |
| 0x74 | NCW_DONE | R | 0 | 이번 call에서 write가 끝난(B 받은) codeword 수 |
- IP1의 0x48 STAT_ADDR, 0x50 ITER_MAX, 0x54 FLAGS, 0x58 HCHG_TH, 0x60~0x70, 0x78, 0x7C는 없다(0을 읽고 쓰기는 무시). 같은 offset의 레지스터는 같은 의미라 PS 드라이버의 공통 코드(start, polling, ERR, CYCLES)를 같이 쓸 수 있다.
- 정의되지 않은 주소는 0, 주소 [1:0]과 WSTRB 무시, 응답 OKAY(`axil_slave`).

### 6.2 호출 규칙 (`ip1_arch.md` 8.2와 같음)
- CTRL 쓰기 cycle s. idle에서 start = 1, op = 1이면 IN_ADDR/OUT_ADDR/NCW를 latch, done_sticky clear, CYCLES/RD_STALL/WR_STALL/NCW_DONE 0, busy. 검사 s + 1 .. v(C_CHK = 2): s + 1에 상수 곱(`IS·NCW`, `OS·NCW`, shift-add)과 33 bit 끝 주소를 레지스터에, v에 판정.
- BAD_DESC: NCW 0 또는 > 65535, `IN_ADDR + IS·NCW > 2^32`, `OUT_ADDR + OS·NCW > 2^32`. MISALIGN: IN_ADDR 또는 OUT_ADDR [2:0] ≠ 0. 둘은 독립. 오류면 시작하지 않는다(CYCLES = C_CHK).
- 종료 e = 마지막 codeword write의 B handshake cycle. CYCLES = e − s(64 bit). done_sticky와 OPS는 e + 1부터. irq = done_sticky.
- busy 중 start는 START_BUSY(op가 틀리면 BAD_OP도). 잘못된 op는 BAD_OP만. 중단/soft reset 없음(IP1과 같음).
- call 중의 descriptor 레지스터 쓰기는 진행 중인 call에 영향이 없다(latch 사용).

### 6.3 DDR 형식
| 버퍼 | 배치 | 길이 |
|---|---|---|
| 입력 | codeword k = `IN_ADDR + IS·k`, 정보 bit j = byte j/8의 bit j%8(LSB 먼저) | IS = K/8 byte(64 bit beat KB개). read 명령 하나(IS·NCW byte)로 batch 전체를 연속으로 읽음 |
| 출력 | codeword k = `OUT_ADDR + OS·k`, codeword bit j = byte j/8의 bit j%8 | OB = N/8 byte, codeword마다 write 명령 하나. OS = OB를 8의 배수로 올린 값(t8만 OB 12 → OS 16). padding byte OB..OS−1은 쓰지 않음 |
- bit 순서는 IP1 출력 hard image(`ip1_arch.md` 8.3, golden `g_pack_bits`)와 같다. 그래서 IP3 출력 image의 정보 부분(앞 K/8 byte)은 IP1의 `out_info` image와 같은 형식이고, IP3 출력 전체를 IP1 입력(LLR int8)으로 바꾸는 일은 ARM(또는 FER loop의 IP5)이 한다.
- K는 64의 배수여야 한다(정보 image가 beat 경계에서 끝남, elaboration 검사). 세 code 모두 만족.

### 6.4 오류 처리
- RRESP/BRESP 오류: ERR.RD_RESP/WR_RESP를 세우고 데이터는 그대로 쓰며 call은 끝까지 간다(IP1과 같음).
- descriptor 검사가 engine의 거절 조건(정렬, 길이 0, 2^32 넘김)을 먼저 막는다.

### 6.5 PS 호출 순서
1. 정보 image(IS·NCW byte)를 쓰고 `Xil_DCacheFlushRange`.
2. `IN_ADDR`, `OUT_ADDR`, `NCW` 중 바뀐 것.
3. `CTRL = 0x11`.
4. `STATUS` polling(busy = 0). done_sticky = 1이면 정상, 아니면 ERR.
5. `ERR`, `CYCLES`, `CYCLES_HI`, `RD_STALL`, `WR_STALL`, `NCW_DONE`.
6. `Xil_DCacheInvalidateRange`(출력 OS·NCW byte).

## 7. 검증 (G4) [측정, 2026-12-04]

| TB | 비교 | 벡터 |
|---|---|---|
| `tb/enc_acc` | `p_o`(MB·Z bit) 대 golden codeword의 parity, `last_o` 매 cycle, golden codeword syndrome 0 | 전부 0, 전부 1, 단일 bit(t8 64, s32 2,048, m128 8,192 전수), 열 경계 쌍, random(밀도 1/2, 1/16, 1/256, 15/16), 열 사이 random 빈 cycle, 연속 codeword의 열 0 바로 시작. RG 1/2/4/8 |
| `tb/ldpc_enc_core` | 출력 beat마다 golden codeword bit(beat 밖 0), `out_last_o`, RTL codeword의 `gd_syndrome` = 0, backpressure 중 출력 유지, 다음 codeword 시작 시점(앞 codeword beat가 FIFO에 다 들어감), `+MEAS` 주기 식과 latency 1 | 위와 같은 종류, 단일 bit 전수(t8, s32, m128), beat 경계 쌍, 입력 gap(PIN 20~100 %), 출력 backpressure(POUT 25~100 %), OFD 2/3/4, RG 1/2 |
| `tb/ldpc_enc_csr` | 매 cycle 참조 모델 대조(읽기 값, start/busy/done, latch된 descriptor, 곱) + coverage 28항목 | random strobe 10^5~2·10^5 cycle × 5 run × 2 code, C_CHK 2/3/5 |
| `tb/ldpc_enc_top` | 출력 영역 byte 전부(guard 64 B 양쪽, stride padding), RTL image syndrome 0, AXI 범위(AR 입력 영역, AW 한 codeword image 안), beat 수, CSR(STATUS, ERR, CYCLES = e − s, RD/WR_STALL, OPS, NCW_DONE, read-back, ID/CONFIG/CODE_ID/CODE_HASH, IP1 전용 주소 0), 거절 call(원인별, AXI traffic 없음, CYCLES 2), BAD_OP, START_BUSY, RRESP/BRESP 창, 2^32 끝 버퍼 | NCW 1/2/3/7/64/500 등, AXI stall 프로파일 0/1/2, t8/s32/m128, RG 1/2, OFD 2/4 |
- run 수, codeword 수, bit 수, mutation 결과는 N4-10 보고(오케스트레이터 로그)에 적는다. 재현: `export T=<test>; ./sim/run.sh`(`sim/tests/enc_acc_*.cfg`, `ldpc_enc_core_*.cfg`, `ldpc_enc_csr_*.cfg`, `ldpc_enc_top_*.cfg`).
- mutation: `sim/mut/m410.py`(돌연변이 정의), `sim/mut/run410.sh`(실행, 환경변수 MS, MT, ONLY, TMO). 27개 모두 검출 [측정, 2026-12-08]: `enc_acc` 6(A1~A6), `ldpc_enc_core` 7(K1~K7), `ldpc_enc_csr` 7(C1~C7), `ldpc_enc_top` 7(T1~T7). 결과 파일 `sim/mut/m410a.txt`(A1~A6, K1), `m410a2.txt`(K2~K7), `m410b.txt`(C, T).
- `tb/ldpc_enc_core`에는 watchdog이 있다(beat가 제시되었거나 codeword가 열려 있는데 20,000 cycle 동안 handshake가 없으면 `TB_TIMEOUT`으로 실패하고 끝냄). 2026-12-07 mutation K2(입력을 영영 받지 않는 core)가 watchdog 없던 TB를 멈춰 `sim/.run.lock`을 약 33시간 잡은 일이 있어 추가했다. `run410.sh`도 시험마다 `timeout`(process group 전체)을 건다.

## 8. 확인하지 못한 것과 위험
- 합성 자원과 timing: 5절은 구조 계수와 추정뿐이다. parity 망(조합 XOR 사슬 최대 약 9입력 + 16:1 mux)이 100 MHz에서 맞는지는 Vivado 리포트로 확인해야 한다. 안 맞으면 parity beat 선택 앞에 레지스터를 둔다(주기 +1).
- 보드의 HP 포트에서 read/write 동시 대역(4.4는 메모리 모델 지연 1의 값).
- FER loop용 연결(data PRNG → IP3 stream → IP5)은 IP5 단계에서 한다. stream core는 정보 beat 64 bit를 받으므로 PRNG 쪽이 64 bit/cycle을 내면 된다.
- golden `enc_qc`가 S[0][NI] < 0인 표를 받으면 정의되지 않은 동작을 한다(C의 음수 나머지). RTL은 그런 표를 elaboration에서 거절한다. 지금 세 표는 해당 없음.
