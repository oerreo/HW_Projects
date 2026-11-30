# C 모델 구조: nand-ecc-subsystem (N2)

**이 그림은 C 모델(`model/src`, `model/tools`)의 구조다. RTL은 아직 없다.** 신호 이름과 비트폭은 C 코드의 변수와 `docs/spec/numeric.md`에서 가져왔고, RTL의 포트나 latency가 아니다(RTL이 생기면 `visual-docs.md`에 따라 별도 그림을 만든다).

- 작성일: 2026-11-27. 근거: `model/src/*.h`와 `*.c`의 `#include` 관계, `model/src/dec_fix.c`, `docs/spec/numeric.md` 4절, `docs/spec/n2_results.md`.
- **주의: 고정소수점 형식 (w_ch, w_m, w_a) = (6, 6, 8)의 불안정이 조사 중(N2b)이다.** 이 문서의 기본 형식은 (6, 7, 8)이다. N2b 결과에 따라 포화 규칙, 폭, 정규화가 바뀔 수 있고 그러면 2절 그림과 `numeric.md`를 같은 커밋에서 고친다. 불안정의 메커니즘은 아직 분석하지 않았다(`n2_results.md` 6.2절 "미확인").

## 1. 모듈 구성과 호출 관계 (block diagram)

화살표는 "A가 B의 헤더를 include해 B를 사용한다"(`#include` 관계)이다. 함수 호출 순서가 아니라 의존 관계이며, 실행 순서는 아래 1.1의 data flow를 본다. `plat`은 메모리 할당 등 공통 층으로 대부분의 모듈이 include하므로 선은 생략했다. 노드 옆 괄호는 프로파일 단위 kernel(`K_*`)에 대응하는 모듈이다(`n2_results.md` 8절 표의 이름).

```mermaid
flowchart TD
    subgraph TOOLS["model/tools"]
        fer["fer<br/>FER 시뮬레이터"]
        io["io<br/>config, code 파일 적재"]
        other["prof, rtab, xdump"]
    end

    subgraph SRC["model/src"]
        plat["plat<br/>공통 (alloc 등)"]
        rng["rng<br/>xoshiro128**"]
        code["code<br/>QC 행렬 적재, syndrome (K_SYND)"]
        enc["enc<br/>encoder (K_ENC)"]
        chan["chan<br/>채널 모델 TLC/MLC (K_CHAN)"]
        sense["sense<br/>감지 격자, read region (K_SENSE)"]
        llr["llr<br/>LLR LUT (K_LLR)"]
        decref["dec_ref<br/>float 참조 decoder<br/>SPA, NMS, OMS"]
        decfix["dec_fix<br/>고정소수점 layered min-sum (K_DEC)<br/>RTL golden"]
        bch["bch<br/>BCH GF(2^14) t=73 (독립)"]
        policy["policy<br/>read retry 정책"]
    end

    fer --> io
    other --> io
    fer --> bch
    fer --> chan
    fer --> code
    fer --> decfix
    fer --> decref
    fer --> enc
    fer --> llr
    fer --> rng
    fer --> sense

    io --> code
    enc --> code
    decref --> code
    decfix --> code
    sense --> chan
    sense --> rng
    llr --> sense
    policy --> sense
    policy --> llr
    policy --> decfix
```

- `bch`는 다른 `src` 모듈을 include하지 않는다(BCH는 비교 경로이고 IP로 만들지 않음, 결정 D9).
- `fer`의 화살표는 `tools/fer.c`의 include 목록 그대로다. `policy`는 `tools/`의 어느 파일도 쓰지 않고 `model/tests/t.c`(`make test`)만 쓴다. read retry 정책의 FER 시뮬레이션은 하지 않았다(`n2_results.md` 10절).
- `prof`, `rtab`, `xdump`(그림의 `other`)는 `io` 외에 각자 `src` 모듈을 직접 include한다(`prof`: bch, dec_fix, dec_ref, enc, llr, rng, sense / `rtab`: chan, sense / `xdump`: chan, dec_fix, enc, llr, rng, sense). 그림에는 묶어서 그리지 않았다.

### 1.1 한 frame의 실행 순서 (data flow, 정수 경로)

`numeric.md` 2~5절의 소비 순서와 kernel 이름을 따른 흐름이다. `fer`가 frame마다 이 순서로 모듈을 부른다고 `numeric.md` 2절에서 읽은 것이며, `fer.c`의 호출 순서를 줄 단위로 확인한 것은 아니다.

```mermaid
flowchart LR
    msg["정보 비트 k = 8192<br/>(rng 출력 비트)"] --> enc["enc<br/>codeword 9216"]
    enc --> chan["chan_sample 2회/셀<br/>(rng) -> q: grid region"]
    chan --> sense["sense<br/>q -> read region reg"]
    sense --> llr["llr<br/>full[q] = lut[map[q]]<br/>int8, w_ch bit"]
    llr --> dec["dec_fix<br/>hard, iters_used, ok"]
    dec --> syn["code_syndrome<br/>(ET-A 및 ok 판정)"]
    syn --> cmp["codeword 비교<br/>FER, undetected 수"]
    enc -. "기대값" .-> cmp
```

## 2. 고정소수점 layered min-sum의 한 layer (data flow)

`dec_fix.c`의 `dfix_decode`에서 layer `L` 하나(Z = 128개 check)를 처리하는 과정이다. 아래는 check 하나(edge `j = 0..dc-1`)에 대한 그림이고, 한 layer에서는 check Z개가 독립이다(한 layer 안에서 variable은 한 번만 나옴, `dfix_init`이 확인). 변수 이름은 `dec_fix.c`와 같다. 이 C 코드에는 shifter가 따로 없고 `row_var[]` 색인으로 APP의 해당 lane을 읽는다. RTL의 barrel shifter(`lane_in`은 shifter 출력, `lane_out`은 역 shift 전 값)에 대응하는 trace 경계 이름이다(`numeric.md` 4.6절).

비트폭 기호: `w_ch` = 채널 LLR 폭(입력의 범위만 정함, decoder 안에서 이 폭으로 포화하지 않음), `w_m` = Q와 R 폭(`mmax = 2^(w_m-1)-1`), `w_a` = APP 폭(`amax = 2^(w_a-1)-1`). 기본 (6, 7, 8)에서 `mmax = 63`, `amax = 127`이다. 포화는 대칭이다(`-2^(w-1)` 안 씀).

```mermaid
flowchart TD
    app_mem[("APP[v]<br/>w_a bit<br/>(초기값 llr[v], w_ch bit 범위)")]
    rstate[("check 상태<br/>min1, min2 (보정 후 크기), idx, sgn<br/>+ edge별 sq[e] (Q 부호)")]

    subgraph P1["phase 1: check마다, edge j = 0..dc-1"]
        direction TB
        rd["a = APP[row_var[e]]<br/>(lane_in, shifter 출력)"]
        rold["ro = r_of(ck, j, e)<br/>m = (j == idx) ? min2 : min1<br/>ro = (sgn XOR sq[e]) ? -m : m<br/>(rold)"]
        qsat["q = sat(a - ro, mmax)<br/>[포화 1: w_m bit]<br/>(Q)"]
        mag["mag = |q|"]
        mm["m1, m2, id 갱신 (초기 m1 = m2 = mmax)<br/>mag < m1: (m2, m1, id) = (m1, mag, j)<br/>else mag < m2: m2 = mag<br/>(엄격 <, 동점이면 앞 edge)"]
        sg["sg ^= (q < 0)<br/>par ^= (a < 0)"]
        rd --> qsat
        rold --> qsat
        qsat --> mag --> mm
        qsat --> sg
    end

    corr["보정 f(m): NMS (m * nms_num) >> 4,<br/>OMS max(m - beta, 0)<br/>min1 = f(m1), min2 = f(m2), idx = id, sgn = sg<br/>sq[e] = (q < 0)"]

    subgraph P2["phase 2: 같은 layer의 check마다, edge j"]
        direction TB
        rnew["rn = r_of(ck, j, e), 새 상태 (rnew)"]
        asat["a_new = sat(q + rn, amax)<br/>[포화 2: w_a bit]<br/>(lane_out, 역 shift 전)"]
        hard["h = (a_new < 0)<br/>hard[v] 갱신, 바뀌면 etb_chg = 1"]
        rnew --> asat --> hard
    end

    app_mem --> rd
    rstate --> rold
    mm --> corr
    sg --> corr
    corr --> rstate
    rstate --> rnew
    qsat -. "q (layer 안에 보관)" .-> asat
    asat --> app_mem
```

포화 위치 요약(`dec_fix.c`, `numeric.md` 4.4절).

| 위치 | 식 | 폭 | 비고 |
|---|---|---|---|
| Q | `q = df_sat(a - ro, mmax)` | w_m | 뺄셈은 넓은 int로 한 뒤 포화 |
| min1, min2 초기값 | `m1 = m2 = mmax` | w_m | 크기가 mmax 이상이면 mmax로 묶임 |
| APP 쓰기 | `a_new = df_sat(q + rn, amax)` | w_a | |
| 채널 LLR 입력 | `|llr| <= 2^(w_ch-1)-1`이어야 함 | w_ch | decoder 안에서 포화하지 않음. 입력 양자화는 `numeric.md` 5절의 `sat(round(...), 2^(w-1)-1)` |

- 부수 관찰 [계산, `n2_results.md` 6.2절]: Q가 w_m으로 포화하므로 `|APP| <= mmax + f(mmax) < 2^w_m`이고, 따라서 `w_a >= w_m + 1`이면 APP 포화(포화 2)는 일어나지 않는다. (6,6,8)의 w_a = 8은 1 bit가 남고 w_a = w_m(예: 6,6,6)이면 APP 포화가 일어난다.
- 조기 종료: ET-A는 iteration 끝에 `code_syndrome(hard) == 0`, ET-B는 iteration 동안 모든 check에서 `par == 0`이고 `hard`가 바뀌지 않았을 때 종료한다(`etb_sat`, `etb_chg`).
- iteration 하나 = layer 0..mb-1(mb = 8)을 이 순서로 처리. decoder의 출력은 `hard[]`, `iters_used`, `ok`다.
- 이 규칙은 N2b 결과로 바뀔 수 있다(위 머리말). 특히 R 크기가 Q의 포화값에 가까울수록 불안정이 심하고(정규화 약함), 메시지 폭을 채널 폭보다 1 bit 넓히면 사라진다는 관찰이 있다([측정], 메커니즘은 미확인).
