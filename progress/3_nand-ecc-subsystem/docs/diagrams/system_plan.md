# 시스템 구조 (계획): nand-ecc-subsystem

**이 문서의 그림은 "계획"이다(N1 스펙 기준). RTL은 아직 없다.** 2026-11-27 N2에서 C 전체 구현(G1)이 끝나, 그림 속 `K_*` kernel의 C 구현은 "C 구현 확인"으로 표시를 갱신했다(아래 2.3절 표와 1.1절 주석). 이 표시는 C 모델에서 동작이 확인됐다는 뜻이며 RTL 구조나 IP 경계가 확정됐다는 뜻이 아니다. IP 구현이 G4(golden 대비 mismatch 0)를 통과하면 실제 구현에 맞춰 다시 갱신한다(`visual-docs.md`). 신호 이름과 비트폭, latency는 확정되지 않았다. C 모델 자체의 그림은 `c_model.md`에 있다.
- **2026-11-30 갱신(N2b, N4 준비 반영)**: 기본 형식은 (w_ch, w_m, w_a) = (6, 7, 8), APP 갱신 규칙은 EXACT(포화 전 차이 사용, `aupd 1`)로 확정됐다(`scope.md` 결정 추가 2, `n2b_results.md`). IP1의 BRAM36은 [계산] **64 / 140**(parity bit 미사용 기준, 사용 시 59)이다(`ip1_arch.md` 4.1절, 13절). 아래 2.1절과 2.2절의 옛 값(BRAM 42, 47~50)은 지우지 않고 정정을 덧붙였다. IP1의 구조 그림은 `ip1_plan.md`.
- **(옛 주석, 2026-11-27) 고정소수점 형식 주의**: 이 문서의 비트폭 (w_m, w_a) = (6, 8)은 N1 후보값이다. N2에서 (6,6,8) 형식이 불안정(FER 바닥, undetected 다수)이어서 기본 형식이 (w_ch, w_m, w_a) = (6, 7, 8)로 바뀌었다(`n2_results.md` 6.2절). 이 변경이 2.2절 메모리 표의 BRAM 계산에 주는 영향은 다시 계산하지 않았다(표는 N1 값 그대로). 형식은 N2b에서 확정된다.

- 작성일: 2026-11-26. 근거: `docs/spec/scope.md`(1~5절, 10절 결정), `docs/spec/code.md`, `docs/spec/channel.md`(이름만 인용), `docs/plan.md`.
- 표기는 `scope.md`를 따른다. **[계산]** 스크립트나 식으로 구한 값(합성, 시뮬레이션, 보드 결과가 아님). **[추정]** 가정이나 판단이 들어간 값. **미확인** 출처나 근거를 확인하지 못한 것. 이 문서에 측정값은 없다.
- 전제(`scope.md` 머리말): Zybo Z7-20(XC7Z020: LUT 53,200, BRAM36 140, DSP 220), PL 100 MHz 단일 클럭 가정, PS(Cortex-A9)가 호스트. 합성 전이라 자원 수치는 확정이 아니다.

## 1. 시스템 data flow (계획)

### 1.1 read 경로와 retry 루프, BCH 비교 경로

C 전체 구성(`scope.md` 2절)의 kernel 경계를 따른 흐름이다. 굵은 이름은 프로파일 단위 kernel(`K_*`)이고, 값은 `scope.md`의 형식(C 전체 구성, 3절, `code.md`)에서 가져왔다. retry와 soft 단계의 상태 기계는 `scope.md` 2.2절이다. BCH 경로는 C 비교용이며 IP로 만들지 않는다(결정 D9).

```mermaid
flowchart TD
    data["정보 비트 8192<br/>(1 KiB 데이터, 방향성 + random 벡터)"]

    subgraph LDPC["LDPC 경로 (주 code, 9216, 8192)"]
        direction TB
        enc["K_ENC<br/>dual-diagonal encoder<br/>정보 8192 -> codeword 9216"]
        chan["K_CHAN, K_RNG<br/>NAND 채널 모델 (TLC fit 표 기본, MLC 해석 병행)<br/>입력: P/E cycle, retention. 정수 표 + xoshiro128**"]
        sense["K_SENSE<br/>read 설정별 감지 격자 -> 구간 index"]
        llr["K_LLR<br/>구간 index -> LLR LUT<br/>w_ch 4/5/6 bit 후보 (N2b에서 결정)"]
        dec["K_DEC (+ K_SYND 조기 종료)<br/>layered NMS/OMS, 고정소수점<br/>출력: 정보 비트 8192, iteration 수, 성공 flag"]
        judge{"성공?<br/>(syndrome = 0)"}
    end

    subgraph POL["K_POLICY: read retry 정책 (scope.md 2.2절)"]
        direction TB
        hard["HARD read (ref0)<br/>hard LLR(+-A)를 같은 decoder에 입력 (D7)"]
        retry["RETRY k = 1..K<br/>ref0 + delta_k 로 hard read 재시도<br/>(delta_k 표는 channel.md)"]
        soft["SOFT: 감지 레벨 hard, +2 -> +4 -> +6<br/>구간 index -> LLR LUT -> soft decode"]
        fail["FAIL (UECC 보고)"]
    end

    subgraph BCHP["BCH 비교 경로 (C만, D9)"]
        direction TB
        benc["K_BCH_ENC<br/>GF(2^14), t = 73, (9207, 8192)"]
        bchan["같은 채널 모델과 hard 감지"]
        bdec["K_BCH_SYND -> K_BCH_BM -> K_BCH_CHIEN<br/>근 수가 차수와 다르면 입력 그대로 (AFF3CT STD 규칙)"]
    end

    cmp["비교: 같은 raw BER 축에서<br/>BCH(hard), LDPC hard, LDPC soft의 FER<br/>+ 평균 read 지연 모델 (scope.md 2.2절, 측정 tau_dec 대입)"]

    data --> enc --> chan
    chan --> sense --> llr --> dec --> judge
    judge -- "예" --> done["판정: 복호 결과 vs 원본 정보 비트<br/>mismatch 수, iteration 수, 단계별 도달"]
    judge -- "아니오" --> pol_in["정책이 다음 단계 선택"]

    pol_in --> hard
    hard -- "DEC_H 실패" --> retry
    retry -- "K회 후에도 실패" --> soft
    soft -- "마지막 레벨 후에도 실패" --> fail
    retry -. "새 감지 요청" .-> sense
    soft -. "더 많은 감지 레벨" .-> sense

    data --> benc --> bchan --> bdec --> cmp
    done --> cmp
    fail --> cmp
```

- 감지 단계마다 `K_SENSE`로 돌아가는 점선이 read retry 루프다(`scope.md` 2.2절의 상태 기계). 이 그림은 흐름의 윤곽이고, 단계별 iteration 상한과 K, delta_k 값은 확정되지 않았다(정책 parameter, `channel.md` 4.2절 참조).
- 지연 모델: `tau_total = tau_hd-sen + tau_hd-xfer + tau_dec + P_hd-fail * (tau_sd-sen + tau_sd-xfer + tau_dec)`는 문헌 식([R7] 식(1))을 retry 단계까지 확장한 합이다. 감지와 전송 시간은 문헌 값(25nm MLC)을 쓰고 그 사실을 명시한다. `tau_dec`은 측정값(C 단독, ARM, PL)을 넣는다(`scope.md` 2.2절).
- 외부 기준 code(CCSDS C2 (8176, 7156), IEEE 802.3an (2048, 1723))는 golden 검증용이고 이 흐름에는 들어가지 않는다(`scope.md` 1절, 6.1절).
- **C 구현 확인(2026-11-27, N2)**: 위 그림의 kernel 중 `K_ENC`, `K_CHAN`, `K_RNG`, `K_SENSE`, `K_LLR`, `K_DEC`, `K_SYND`, BCH 4종(`K_BCH_*`), read retry 정책(`K_POLICY`)은 `model/src`에 C로 구현되어 `make test` 49항목이 failed 0이다([측정], 수퍼바이저 재실행, 근거 `n2_results.md` 1절). 단 `K_POLICY`는 기능이 `make test`에서 동작하는 것만 확인했고 정책의 FER과 지연 곡선은 돌리지 않았다(`n2_results.md` 10절). BCH는 GF(2^14), t = 73, (9207, 8192)로 구현했다. 단계별 iteration 상한, K, delta_k 값은 여전히 확정되지 않았다.

### 1.2 FER loop 모드 (PL 채널 에뮬레이터, 결정 D8)

DDR 경로 없이 PL 안에서 한 바퀴 도는 측정 도구 모드다(`scope.md` 5.1절). D8 결정에 따라 IP1이 G4를 통과한 뒤 착수한다(순서상 IP1 단독 G6 다음). 이 모드는 실제 SSD read 경로(workload A)가 아니라 FER 깊이용 측정 도구(workload B)이며 Amdahl 분석에서 따로 분리한다(`scope.md` 5.3절, 7절).

```mermaid
flowchart LR
    prng["data PRNG<br/>(정보 비트 생성)"] --> enc["ldpc_enc (IP3)"]
    enc --> emu["chan_emu (IP5)<br/>xoshiro128** lane G개 + 이산 역CDF"]
    emu --> llrg["llr_gen (IP2)"]
    llrg --> dec["ldpc_dec (IP1)"]
    dec --> cmp["비교와 계수기<br/>(CSR로 통계 노출)"]
    prng -. "같은 정보 비트" .-> cmp
```

- 구조는 계획(`scope.md` 5.1절)이고 bit-exact 확인은 C replay(같은 seed)로 한다. 1e5 codeword 구간의 codeword별 checksum과 실패 index 목록 비교까지이며 긴 실행은 계수만 쓴다(`scope.md` 5.1절 검증 서술).
- 처리량 [계산, `s1calc.txt` 5절, 100 MHz 가정, 합성 전]: 평균 iteration 2에서 86,806 codeword/s, 5에서 71,124, 10에서 36,088 codeword/s(lane G 8, 10 iteration은 G 4~16 구간). `scope.md` 5.1절 표를 그대로 옮겼다.

## 2. IP 분할 후보와 PS/PL 경계 (계획)

근거: `scope.md` 4절(IP 목록 4.1, 데이터 경로 4.2, IP1 인터페이스 4.3, 메모리 4.4), 5절. 아래의 "각 kernel이 PS에 남는가 PL로 가는가"는 `scope.md` 4.1절의 IP 목록과 7절의 오프로드 순서에서 읽은 대응이며, 표기하지 않은 kernel(`K_SENSE`, `K_POLICY`, BCH, 채널 모델)의 배치는 `scope.md`가 따로 정하지 않았다. 그 부분은 아래에 "PS(C)"로 그렸지만 [추정]이다.

```mermaid
flowchart TB
    subgraph PS["PS: ARM Cortex-A9 (bare-metal C, 호스트)"]
        direction TB
        cfw["C 전체 (golden = SW baseline)<br/>같은 소스가 PC와 ARM에서 동작"]
        ctl["오프로드 제어, K_POLICY (retry 상태 기계), 통계 수집,<br/>벡터 준비와 결과 비교, PMU cycle counter 프로파일"]
        bchps["BCH (C만, IP 없음, D9)"]
        ddr[("DDR3L (1 GB) [R51]<br/>입력 LLR / 구간 index<br/>출력: 정보 비트 + 상태 8 B")]
    end

    subgraph PL["PL: 100 MHz, 단일 클럭 (가정)"]
        direction TB
        top["top (RTL)<br/>AXI4-Lite CSR + HP AXI master (read/write engine)<br/>IP 간 stream, FER loop 모드"]
        ip2["IP2 llr_gen (RTL, 2순위)<br/>구간 index -> LLR LUT<br/>page/read 설정별 표는 CSR로 적재"]
        ip1["IP1 ldpc_dec (RTL + datapath는 RTL 또는 Catapult, 1순위)<br/>Z = 128 lane, layered NMS/OMS<br/>스케줄러, 주소/ROM, shifter, 메모리, 조기 종료, CSR"]
        ip3["IP3 ldpc_enc (RTL, 3순위)<br/>dual-diagonal encoder"]
        ip5["IP5 chan_emu (RTL, 선택, 4순위, D8)<br/>xoshiro128** + 이산 역CDF"]
    end

    cfw --- ctl
    ctl -- "AXI4-Lite: CTRL, STATUS, IN_ADDR, OUT_ADDR, NCW,<br/>ITER_MAX, FLAGS, 통계, CYCLES(64 bit)" --> top
    top -- "HP 포트 (AXI3, 64 bit)<br/>descriptor + start 1회, polling" --> ddr
    ddr -. "cache flush / invalidate는 ARM 담당<br/>(ACP 미사용, llm-pim-soc와 같은 방식)" .-> ctl
    top --> ip1
    top --> ip2
    top --> ip3
    top --> ip5
    ip2 --> ip1
    ip3 -. "FER loop" .-> ip5
    ip5 -. "FER loop" .-> ip2
    bchps -.- cfw
```

### 2.1 IP 목록 (scope.md 4.1절)

| IP | 기능 | 방식 | 순서 | 자원 [추정] |
|---|---|---|---|---|
| IP1 `ldpc_dec` | layered NMS(OMS는 쓰지 않음, 2026-11-30), Z = 128 lane, 메모리, shifter, 조기 종료, 통계 | 스케줄러·주소/ROM·shifter·메모리·ET·CSR·AXI는 RTL. lane datapath(CNU/VNU)는 RTL 먼저, 같은 포트의 Catapult 버전으로 QoR 비교(선택, D4) | 1 | LUT 20k~28k(shifter 8.2k + lane 10~15k + control 2~5k), BRAM36 42, DSP 0 (합성 전, 근거 약함). (2026-11-30 정정: LUT [추정] 22.3k~27.8k(IP1만), BRAM36 [계산] 64, DSP 0. 쓰기 shifter는 상대 shift로 없앰) |
| IP2 `llr_gen` | 감지 구간 index -> LLR LUT | RTL, IP1 입력단에 붙임 | 2 | LUT 1k 미만 |
| IP3 `ldpc_enc` | dual-diagonal encoder | RTL | 3 | 약 2k LUT |
| IP5 `chan_emu` (선택) | xoshiro128** lane + 이산 역CDF | RTL | 4 (D8) | G = 8 lane 약 3k~5k LUT, BRAM36 4 |
| top | AXI4-Lite CSR, HP AXI master, IP 간 stream, FER loop 모드 | RTL | 함께 | - |
| BCH | - | C만 (D9) | - | - |

- 시스템 합 [추정, 합성 전]: LUT 27k~40k(53,200의 51~75%), BRAM36 47~50. (2026-11-30 정정: IP1 BRAM36이 64가 되어 BRAM 합 47~50은 옛 값이다. IP2/IP3/IP5를 더한 합은 다시 계산하지 않았다. IP1 LUT [추정]이 22.3k~27.8k라 시스템 합이 넘칠 수 있고, 그 경우 P = 64(BRAM36 39, 549 cycle/iteration [계산])가 첫 대안이다.) LUT가 빠듯하면 IP1의 P = 64가 첫 대안이다. 결정 D1(`scope.md` 10절 결정)은 LUT 추정이 합성 전 값이므로 N4 첫 모듈에서 구조 기준으로 다시 계산하고, 사용자 Vivado 리포트 전에는 확정 수치로 쓰지 않으며, lane 수를 parameter로 줄일 수 있게 설계한다고 정했다.
- 데이터 경로는 AXI DMA + AXI-Stream이 아니라 자체 HP AXI master로 정했다(D5, `scope.md` 4.2절). 근거는 서버에서 전 경로를 Questa로 검증할 수 있다는 점(DMA IP 모델은 Vivado가 생성해야 해 이 서버에서 검증 불가), 호출 비용, llm-pim-soc의 `axi_rd_eng`/`axi_wr_eng` 설계 재사용이다.

### 2.2 IP1 입출력과 메모리 (scope.md 4.3, 4.4절)

| 항목 | 내용 |
|---|---|
| DDR 입력 형식 0 | codeword당 LLR 9216 B(int8, w_ch bit 부호 확장), 연속 배치 (v1, D6) |
| DDR 입력 형식 1 (`llr_gen` 경유) | 구간 index 4 bit x 16개/beat -> 576 beat/codeword [계산]. IP2 단계에서 추가(D6) |
| DDR 출력 | codeword당 정보 비트 1024 B + 상태 8 B(iteration 수, 성공 flag, syndrome 결과) |
| golden 비교 단위 | codeword별 (출력 비트, iteration 수, 성공 flag). 내부 dump(layer별 APP)는 RTL TB에서만 |
| APP 메모리 (ping-pong 2 codeword) | 1024 bit x 144, BRAM36 15 ((w_m, w_a) = (6, 8), [계산]) (2026-11-30 정정: LLR buffer 768 b x 144 BRAM36 12 + APP 1024 b x 72 BRAM36 16 + hard 128 b x 144 BRAM36 2. 이유: SDP RAM은 쓰기 포트가 하나라 ping-pong을 RAM 하나로 못 둠, `ip1_arch.md` 4.1~4.2절) |
| R 메모리 (edge별, v1) | 768 bit x 273, BRAM36 11 [계산] (2026-11-30 정정: (6, 7, 8) 기준 896 bit x 273, BRAM36 14) |
| Q 버퍼 | 1152 bit x 35(겹침 시 70 deep), BRAM36 16 [계산] (2026-11-30 정정: Q ring 1280 bit x 64 = {ha, d 9 bit}, BRAM36 20) |
| BRAM 합 | 15 + 11 + 16 = 42 / 140 [계산] (2026-11-30 정정: 12 + 16 + 2 + 14 + 20 = **64 / 140** [계산], parity 사용 시 59) |

- CN 메시지 압축 저장(R 압축, BRAM36 2 + FF 16,384)은 v2 실험이다(D2).

### 2.3 kernel 대응 (PS와 PL, 계획)

`scope.md` 7절의 오프로드 순서(IP1 단독 -> +IP2 -> +IP3 -> FER loop(+IP5))와 4.1절의 IP 기능에서 읽은 대응이다. 프로파일에서 시간 비중이 큰 쪽이 먼저 오프로드된다는 것이 방식이고, 비중은 N3에서 ARM으로 재서 정한다. 아래 "PC 측정" 열은 N2의 PC 프로파일(`n2_results.md` 8절, [측정], m128, TLC P/E 3000·30일 LSB, 300 frame 평균, gcc 8.5 `-O2`, core 1개)이고 **ARM 값이 아니다**. 이 값은 workload B(FER 시뮬레이션) 시간 구성이며, ARM의 비중과 가속비는 N3 전까지 측정 전이다.

PC 프로파일 비중 [측정, PC]: hard 조건(raw BER 2.6e-3, 평균 2.15 iteration) 합 0.750 ms/codeword, soft +6 조건(raw BER 1.5e-2, 평균 5.33 iteration) 합 1.792 ms/codeword.

| kernel (`scope.md` 2절) | C 구현 | PC 측정 (hard / soft +6, 비중) | 오프로드 대상 IP | 비고 |
|---|---|---|---|---|
| K_DEC (+ K_SYND) | C 구현 확인 (fix(6,7,8)) | K_DEC 0.633 / 1.677 ms (84.4% / 93.6%), K_SYND 0.0074 ms (1.0% / 0.4%) | IP1 | 1순위. ARM 단독은 [추정] 5~10 ms/codeword(10 iteration, N1 값, 아직 ARM 미측정), IP1은 [계산] 2,771 cycle(10 iteration) = 27.7 us(100 MHz). 단독 가속비 [추정] 약 180~360배(N3 프로파일로 대체). 참고: PC에서 iteration당 약 0.29~0.31 ms |
| K_LLR | C 구현 확인 | 0.0019 / 0.0018 ms (0.2% / 0.1%) | IP2 | 2순위. PC 비중이 매우 작아 workload B에서도 오프로드 이득이 작을 수 있음(N3에서 ARM으로 재확인) |
| K_ENC | C 구현 확인 | 0.041 / 0.040 ms (5.5% / 2.2%) | IP3 | 3순위. FER loop에 필요 |
| K_CHAN, K_RNG, K_SENSE | C 구현 확인 | K_CHAN 0.064 / 0.061 ms (8.5% / 3.4%), K_SENSE 0.0018 / 0.0018 ms (0.2% / 0.1%), K_MSG 0.0019 ms | IP5(FER loop 모드에서만) | 4순위, 선택. workload B(FER 시뮬레이션) 전용, read 경로(workload A)에는 없음 |
| K_POLICY | C 구현 확인 (기능만, FER/지연 곡선 미실행) | 미측정 | PS 유지 | 상태 기계가 작음(`scope.md` 2절 "작음"). "PS 유지"는 [추정] |
| BCH 4종 | C 구현 확인 | ENC 0.069 / SYND 0.725 / BM 0.020 / CHIEN 0.142 ms (복호 합 0.887 ms) | PS 유지 | C 비교용만(D9) |

- PC 값 조건과 합계는 위 문단 참고. `K_DEC`가 PC에서 workload B 시간의 84~94%이고, 정수 decoder가 float NMS-L(0.435 / 1.052 ms)보다 느리다(PC 최적화 안 함).
- 표의 "IP1 [계산] 27.7 us"와 PC 측정(10 iteration이 아니라 평균 2.15~5.33 iteration)은 iteration 수 조건이 달라 직접 나누지 않는다. ARM 대비 가속비는 N3 이후에 계산한다.

## 3. 열린 항목과 한계

- **새 위험 (2026-11-30)**: 차수 2 열(dual-diagonal)의 실패 모드. 방향성 frame `d_deg2`의 사슬 p1..p7(같은 lane에 오류 7개)이 hard 입력에서 상한 20 iteration에 실패한다(잔여 8 bit, 불만족 check 1개) [측정, agent 보고, `data/README.md` 2절]. N2b에서 chmax/mmax 비가 0.5인 형식((6,6), (5,6), (4,5))의 1~2 bit 실패로 관찰된 같은 계열이며 (6,7,x)에서는 없었다(`n2b_results.md` 1.6절). random 탐색 3,000 frame(+6 soft)에서는 parity 열에만 남는 실패가 0개였다. 값 수준 추적은 하지 않았고 error floor 판단(C3)과 함께 PL 채널 에뮬레이터의 깊은 FER에서 본다(`scope.md` 결정 추가 2의 위험 (b)).

- 이 문서는 구현 전 그림이다. IP 경계의 포트, 타이밍, latency, valid/ready 여부는 `docs/spec/hierarchy.md`(N4 전에 고정)가 원본이 되며 아직 없다.
- 자원, throughput, 가속비는 모두 [계산] 또는 [추정]이고 합성, 시뮬레이션, 보드 측정이 아니다. 특히 IP1의 LUT 20k~28k와 시스템 합 27k~40k는 근거가 약한 [추정]이다(`scope.md` 4.5절).
- 주 code의 FER은 N2에서 측정했다(`n2_results.md` 4절: 예 AWGN 4.0 dB fix(6,7,8) 1.11e-4, 오류 14개 / 126,259 frame). 낮은 FER 점은 오류 frame이 50개 기준에 못 미친다. FER ≥ 약 1e-5에서 error floor 징후는 관찰되지 않았으나 1e-5 아래는 보지 못했다(결정 C3 조건은 이 범위에서 "관찰되지 않음"). 최소 거리와 trapping set 분석은 하지 않았다(미확인). girth 6은 조건부 수용(결정 C3) 유지.
- "PS가 K_POLICY를 유지"와 "K_SENSE가 IP5 쪽에 속함"은 `scope.md`가 명시하지 않아 이 문서에서 정리한 [추정]이다.
- HP 포트 실효 대역폭은 미측정이다(`scope.md` 8절). llm-pim-soc의 대역폭 측정 결과를 재사용할 계획이다.
