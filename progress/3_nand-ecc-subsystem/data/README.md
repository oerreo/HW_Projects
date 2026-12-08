# data: nand-ecc-subsystem

Test data(G2)는 세 종류다: (1) 공인/외부 데이터(행렬, 참조 구현, 문헌 수치), (2) 방향성 벡터, (3) random 벡터. (2)와 (3)은 golden model(`model/src`)이 기대값을 만든다. RTL TB는 이 파일을 읽거나, 같은 값을 DPI-C로 golden API(`model/src/gapi.h`, 표는 `model/README.md`)에서 직접 받는다.

외부 원본(행렬, 문서, 참조 구현 소스와 빌드)은 저장소에 넣지 않는다. `data/third_party/`(`.gitignore` 대상)에 받고, 저장소에는 받는 스크립트와 SHA-256 목록만 둔다. 논문에 인쇄된 수치만 출처와 함께 `data/params/`에 텍스트로 둔다(결정 H5). 생성 벡터(`data/vec/`, 약 43 MB)도 커밋하지 않고 생성 명령과 checksum(`data/scripts/vec.sha256`)만 둔다.

## 받는 방법과 생성 명령 (프로젝트 디렉토리에서)
```sh
sh data/scripts/fetch.sh               # 외부: 행렬, 참조 곡선, 문서. 끝에 checksums.sha256 검증
sh data/scripts/build_aff3ct.sh        # 외부: AFF3CT v4.7.4 clone + 패치 + 빌드 (-j1, 이 서버에서 약 20분)
cd model && make ext                   # C2 alist 생성(c2_alist.py), 자체 code의 alist 내보내기(qc2alist.py)
cd model && make && make vec           # 방향성 + random 벡터를 data/vec/에 생성하고 vec.sha256과 비교 (약 20초)
```
- `make vec`(= `sh tools/vec.sh`, `make test`에도 포함)는 `model/cfg/vec.cfg`(출력 위치, code와 채널 표 경로, `rand_frames 100`, `search 3000`)를 읽어 `model/build/vgen`을 실행한다. 명령행 인자는 쓰지 않는다(`process-privacy.md`). 설정 값은 같은 이름의 환경변수로 바꿀 수 있다(예: `rand_frames=1000`). 바꾸면 checksum이 달라지므로 그 실행은 비교 대신 `VEC_UPDATE=1`로 새 목록을 만들거나 다른 `out_dir`을 쓴다.
- checksum이 같다는 것은 이 서버(gcc 8.5, glibc libm)에서의 재현이다. 정수 경로(난수, 감지, LLR 정수 표, decoder)는 플랫폼과 무관하지만, 채널 표(T, LLR LUT)는 double과 `erfc`/`log`로 만들므로 다른 libm에서는 마지막 bit가 달라질 수 있다. 그때는 vec 파일 전체가 아니라 같은 seed의 재생성으로 비교한다. ARM baseline은 이 문제를 피하려고 표를 PC에서 만들어 C 배열로 넣는다(`fpga/README.md`).
- 받은 날짜: 2026-11-26. 요청은 일반 curl/git만 쓰고 개인 정보를 넣지 않았다. 벡터 생성: 2026-11-30.
- `build_aff3ct.sh`는 공용 서버 규칙 때문에 (1) 빌드를 비공개 runtime 디렉토리의 symlink 경로로 실행해 컴파일러 명령행에 프로젝트 경로가 나오지 않게 하고, (2) `aff3ct_argfile.patch`로 `main()`이 인자 없이 시작되면 환경변수 `A_ARGS`가 가리키는 파일에서 옵션을 읽게 한다(패치는 `src/main.cpp`의 `main` 한 곳, 22줄). 실행은 `model/tools/aff.sh`.

## 1. 공인/외부 데이터

| 파일 (`data/third_party/`) | 출처 | 라이선스/재배포 | 용도 |
|---|---|---|---|
| `alist/eth_1723_2048.alist` | github.com/aff3ct/configuration_files, commit 9d72575, `dec/LDPC/10GBPS-ETHERNET_1723_2048.alist` | 저장소에 license 파일 없음(GitHub API 404), **미확인**. 행렬 자체는 IEEE 802.3an 규격 | 외부 기준 code 1: (2048, 1723) RS-LDPC, 384 x 2048, (6, 32)-regular. GF(2) rank 325(`make test`) |
| `alist/eth_alt_1723_2048.alist` | 같은 저장소 `..._ALT_...` | 위와 같음 | 받기만 함(비교에는 쓰지 않음) |
| `refs/eth_flood_spa_i100.txt`, `refs/eth_hlay_spa_i100.txt`, `refs/eth_flood_nms_i30.txt` | github.com/aff3ct/error_rate_references, commit 51dff02 | license 파일 없음, **미확인** | 참조 구현(AFF3CT v1.3.2, 2018)의 BER/FER 곡선. 명령행이 파일 머리에 있다(AZCW, AWGN BPSK, Eb/N0, flooding SPA 100 it / horizontal layered SPA 100 it / flooding NMS 0.5 30 it, syndrome 정지, 오류 frame 100). flooding SPA 파일은 DOI 10.1109/GLOCOM.2009.5425510을 단다 |
| `docs/ccsds_131x1o2e2s.pdf` | ccsds.org/Pubs/131x1o2e2s.pdf (CCSDS 131.1-O-2, 2007, Historical) | CCSDS 문서는 무료 공개, 복제 조건 문구 **미확인** | C2 (8176, 7156) Table 2-1(circulant 위치), 그림 A-2(BLER) |
| `alist/ccsds_c2_7156_8176.alist` | 위 PDF에서 `c2_alist.py`가 생성(`make ext`) | 생성물, 커밋 안 함 | 외부 기준 code 2: 1022 x 8176, 행 weight 32, 열 weight 4, rank 1020 → k 7156(`make test`). sha256 44d08ecd... (재생성 시 같은 값) |
| `docs/cui_todaes2021.pdf` | xiaorz.github.io/paper/TODAES2021-Cui.pdf ([R5]) | 논문 PDF, 재배포 안 함 | TLC fit 표 A1~A3의 출처. 수치는 `params/`에 옮김 |
| `docs/pan_fast2011.pdf` | usenix.org/event/fast11/tech/full_papers/Pan.pdf ([R3]) | 재배포 안 함 | MLC 모델의 효과 순서 확인(2.4절, Fig. 1) |
| `aff3ct/` | github.com/aff3ct/aff3ct tag v4.7.4(f6aabe7) + submodule(MIPP, date, cli, streampu와 그 rang, cpptrace, json) | MIT (`aff3ct/LICENSE` 확인) | 참조 구현. 빌드 산출물 `aff3ct/build/bin/aff3ct-4.7.4` |

- checksum: `data/scripts/checksums.sha256`(위 표의 받은 파일 8개, `fetch.sh`가 매번 검증). 생성 alist는 `make test`가 구조(크기, weight, rank)로 검사한다.
- 외부 기준과의 비교 결과(`docs/spec/n2_results.md` 2~5절, N2): 802.3an을 같은 decoder로 복호해 참조 곡선과 비교(3.4~3.8 dB 6개 |z| ≤ 1.02, 4.0 dB는 약 2σ 낮음, 독립 seed와 직접 빌드한 AFF3CT로 재확인), C2는 문서 그림 A-2와 그림 읽기 정밀도 안에서 일치, 같은 행렬로 AFF3CT v4.7.4와 FER 비교(16개 점, 통계 오차 안). frame 단위 비교는 하지 않았다(AFF3CT의 잡음 생성이 다름).

| 파일 (`data/`, 커밋) | 내용 |
|---|---|
| `params/tlc_cui2021.txt` | 문헌 parameter 표: [R5] Table A1~A3의 인쇄 수치(정규화 평균과 표준편차, P/E 500~5000, 15/30/90일). PDF 텍스트층에서 옮김. A3 P/E 2000의 P0 σ = 18.1(비단조)은 인쇄된 그대로. 기본 조건 P/E 3000, 30일 |
| `scripts/fetch.sh`, `scripts/checksums.sha256` | 받기와 검증 |
| `scripts/build_aff3ct.sh`, `scripts/aff3ct_argfile.patch` | 참조 구현 빌드 |
| `scripts/c2_alist.py` | C2 alist 생성(Table 2-1의 상대 위치와 절대 위치를 서로 검사, 행/열 weight 검사) |
| `scripts/vec.sha256` | 생성 벡터 25개 파일의 SHA-256(`make vec`이 비교) |

- 공개 raw NAND 측정 데이터셋은 찾지 못했다(서베이 1.5). 대체 근거: 문헌 fit 표([R5]) + 해석식 raw BER과 정수 샘플러 Monte Carlo의 일치(`make test`) + decoder의 외부 code 교차 검증. MLC 해석 모델([R3])의 식 세부는 미확인(`channel.md` 9절).

## 2. 방향성 벡터 (`data/vec/d_*.txt`, `t_*.txt`)
생성기 `model/tools/vgen.c`. 기본 decoder는 IP1 기본 형식: EXACT (w_ch, w_m, w_a) = (6, 7, 8), NMS 12/16, ET-A, 상한 20(`D0`). 집합마다 decoder 설정이 하나이며 파일의 `C` 줄에 있다. 주 code는 m128 (9216, 8192), 축소 code t8 (96, 64, Z 8), s32 (2304, 2048, Z 32). hard 입력은 ±15(결정 추가 2의 hard 크기). 수치는 `data/vec/MANIFEST.txt`에서 옮겼다 [측정, 2026-11-30].

| 집합 | code, decoder | frame | 내용 | 용도 (RTL에서 보는 것) | 결과 요약 [측정] |
|---|---|---|---|---|---|
| `d_zero` | m128, D0 | 4 | all-zero codeword, LLR 전부 +31(최대) / +15 / +1(최소) / 0 | 초기화, 1 iteration ET-A, 최소 크기 입력 | 4개 모두 1 iteration ok |
| `d_maxmin` | m128, D0 | 8 | random codeword ±31, ±1, ±15, 전부 -31 / -1(all-ones word), 균일 잡음 LLR, 크기 1..31 ramp, 전부 0 LLR | 입력 범위 끝, 부호 규약(0 = bit 0), 상한까지 도는 실패 frame(잡음), 전부 0 입력이 0 codeword로 끝나는 undetected | ok 4, 실패 2(잡음 frame은 상한 20, 4,597 bit), undetected 1(전부 0 LLR) |
| `d_sat` | m128, (6,7,8) EXACT, ET none, 8 it | 7 | |LLR| 29..31, 강한 오류(-31) 0/1/4/16/64개 | Q 포화(mmax 63)와 APP 포화(amax 127), 조기 종료 없는 고정 iteration 모드 | 7개 모두 맞게 수렴(8 iteration) |
| `d_sat_sat` | 같은 LLR, **SAT** (AUPD = 0) | 7 | `d_sat`과 같은 입력 | SAT 규칙 회귀(parameter `AUPD = 0`) | 7개 모두 실패, 그중 6개 undetected(거리 8,192, 정보 비트 전부 반전) |
| `d_single` | m128, D0 | 144 | hard ±15, block 열 72개 각각의 lane 0과 Z−1에 오류 1개 | 정보 열(0..63), p0(64), dual-diagonal(65..71) 모든 열의 shifter 끝 lane | 144개 모두 1 iteration ok |
| `d_layer` | m128, D0 | 16 | layer마다 (a) 같은 check의 edge 0, 1에 오류 2개 (b) 그 layer의 check 8개에 오류 1개씩 | 같은 check의 두 오류(부호 곱이 다시 맞는 경우), 한 layer에 몰린 오류 | 16개 모두 1 iteration ok |
| `d_deg2` | m128, D0 | 16 | 차수 2 열: 인접 dual-diagonal 쌍 p_r/p_{r+1}(lane 0, 64), 사슬 p1..p7(같은 lane 7개), p0+p1; 탐색(+6 soft α 2.15 seed 21에서 잔여 오류가 parity 열에만 있는 실패 frame) | dual-diagonal 경로, 두 번째 실패 모드(결정 추가 2 위험 (b)) | 사슬 p1..p7 두 frame이 **상한 20에서 실패**(잔여 8 bit, 불만족 check 1개). 나머지 14개 ok. 탐색 3,000 frame에서 해당 실패 0개 |
| `d_itcap20` | m128, D0 | 4 | +6 soft α 2.1 seed 23에서 상한 40으로 돌려 정확히 20에서 수렴(2)과 25, 26 iteration이 필요한(상한 20에서 실패) frame(2) | iteration 계수기와 상한 비교, 상한에서의 ok 판정 경계 | ok 2(it 20), 실패 2(it 20, 잔여 43, 39 bit) |
| `d_itcap5` | m128, D0 상한 5 | 8 | hard α 1.6 seed 24에서 정확히 5에서 수렴(4), 6..15 필요(4) | `ITER_MAX` 레지스터 값이 20이 아닐 때 | ok 4, 실패 4 |
| `d_undet_sat` | m128, (6,7,8) **SAT**, ET none, 40 it | 4 | +6 soft α 2.0 seed 25에서 SAT가 잘못된 codeword로 끝나고 EXACT는 맞는 frame(9 frame 탐색에서 4개) | SAT 붕괴의 재현(undetected), 시험 모드의 undetected 계수 | 4개 모두 undetected(거리 8,192) |
| `d_undet_exact` | 같은 LLR, EXACT | 4 | `d_undet_sat`과 같은 입력 | 같은 입력에서 EXACT가 붕괴하지 않음 | 4개 모두 ok, 오류 0 |
| `d_t8` | t8, D0 | 4,656 | hard ±15 random codeword, 단일 오류 96개 전부 + 이중 오류 4,560개 전부(weight 2까지 전수) | 작은 code에서 짧은 시뮬레이션으로 전 위치 확인 | ok 4,608, 실패 48(그중 undetected 8: t8의 최소 거리가 작아 이중 오류가 다른 codeword로 감). 단일 오류는 모두 정정 |
| `d_s32` | s32, D0 | 3,304 | hard ±15, 단일 오류 2,304개 전부 + random 이중 오류 1,000개(seed 32) | Z 32 축소 IP(parameter Z) | 모두 ok(최대 2 iteration) |
| `t_llr` | - | 표 | read 설정 hard(α 1.6, ±15), +2, +4, +6(α 2.0, scale 3, w 6)마다 grid region q = 0..15 → read region → int8 LLR, float LLR | IP2 `llr_gen`의 입력 공간 전수 | 4 설정 x 16 항목 |
| `t_cell` | - | 표 | 셀 하나의 감지(numeric.md 3.2): state 8개 x 격자점 15개마다 u = T − 1, T와 u = 0, 0xFFFFFFFF(226줄). raw xoshiro128** 출력(seed 2개 x stream 8개 x 8 word), T 표 | IP5 `chan_emu`의 비교 경계 규칙(u = T이면 위 구간)과 난수/seed | - |

## 3. random 벡터 (`data/vec/r_*.txt`)
frame f는 `model/tools/fer.c`와 같은 frame이다: `rng_seed(seed ^ (point << 48), f)`로 정보 비트(32비트씩) → `enc_qc` → 셀마다 `chan_sample`(정수 역CDF) → `llr_map`. 채널은 TLC fit [R5] P/E 3000, 30일, LSB page, σ 배율 α(자체 knob), 감지 격자 15점 x 2.0, soft 간격 2 step. 기대값은 golden decoder. **`r_h1..r_s3`은 ARM baseline의 조건 H1..S3과 같은 seed, point, frame이다**(앞 100 frame. `fpga/sw/tools/nb.cfg`).

| 집합 | code, decoder | 입력 | α (raw BER, 해석식) | seed, point | frame (기본) | 결과 [측정]: 실패, 평균 / 최대 iteration |
|---|---|---|---|---|---|---|
| `r_h1` | m128, D0 | hard ±15 | 1.4 (2.626e-3) | 501, 0 | 100 | 0, 2.13 / 3 |
| `r_h2` | m128, D0 | hard ±15 | 1.6 (5.428e-3) | 501, 1 | 100 | 0, 3.69 / 7 |
| `r_h3` | m128, D0 | hard ±15 | 1.7 (7.163e-3) | 501, 2 | 100 | 0, 5.25 / 11 |
| `r_s1` | m128, D0 | +6 soft, LUT scale 3 | 1.9 (1.111e-2) | 507, 0 | 100 | 0, 2.82 / 4 |
| `r_s2` | m128, D0 | +6 soft | 2.0 (1.326e-2) | 507, 1 | 100 | 0, 3.47 / 6 |
| `r_s3` | m128, D0 | +6 soft | 2.1 (1.546e-2) | 507, 2 | 100 | 1 (상한 실패), 5.17 / 20 |
| `r_h2_sat` | m128, SAT (AUPD = 0) | hard ±15 | 1.6 | 501, 1 | 100 | 0, 3.69 / 7 (ET-A 운용에서는 EXACT와 같음) |
| `r_s32` | s32, D0 | +6 soft | 2.2 (1.771e-2) | 509, 0 | 400 | 128, 10.52 / 20 |
| `r_t8` | t8, D0 | +6 soft | 2.4 (2.224e-2) | 510, 0 | 2,000 | 19 (undetected 3), 1.36 / 20 |
- frame 수는 `rand_frames`(m128 집합, s32는 4배, t8은 20배)로 바꾼다. RTL 시뮬레이션 시간에 맞춰 늘리거나 줄인다. seed와 point는 코드에 고정이고 파일의 `#` 줄과 `MANIFEST.txt`에 기록된다.
- 더 큰 random 회귀는 파일 대신 DPI-C로 golden을 직접 부른다(`g_frame` + `g_decode`, `model/README.md`).

## 벡터 파일 형식
한 줄에 한 record. 모든 값은 정수다(채널 표의 float LLR은 C99 hex float `%a`).
```
# set <name>: <purpose>                       설명, 탐색 조건과 결과
C <code> <wc> <wm> <wa> <corr> <par> <iters> <et> <aupd>     집합 전체의 decoder 설정 (corr 0 NMS par = nms_num/16, 1 OMS par = beta;
                                                               et 0 none / 1 ET-A / 2 ET-B; aupd 0 SAT / 1 EXACT)
F <index> <tag>                               frame 시작 (tag = 오류 위치나 seed/frame)
L <hex>                                       decoder 입력 n개, 값마다 2자리 hex(int8 2의 보수), index 순서
W <hex>                                       보낸 codeword, bit 압축: hex 문자 k = bit 4k..4k+3 (bit 4k가 LSB)
E it=<사용 iteration> ok=<ok flag> synd=<출력의 불만족 check 수> nerr=<W와 다른 bit 수> undet=<ok이고 nerr > 0> hh=<출력의 FNV-1a 32>
H <hex>                                       decoder 출력 hard decision, W와 같은 압축
END frames=<N>
```
- RTL 비교 단위(`scope.md` 4.3): codeword별 (출력 bit = `H`, iteration 수 = `it`, 성공 flag = `ok`). `synd`, `nerr`, `undet`은 TB의 통계 확인용이다. 중간 값(layer별 lane 입력, Q, check 상태, R, APP)은 파일에 넣지 않고 DPI-C trace API로 받는다.
- hash: FNV-1a 32(초기값 0x811C9DC5, 곱 0x01000193)를 bit 배열(값 0/1인 byte n개)에 적용한 값. ARM baseline의 기대값 hash와 같은 정의다.
- `t_llr.txt`: `T <levels> <alpha> <w> <scale 또는 hard A> <q> <read region> <int8 LLR> <float LLR>`. `t_cell.txt`: `S <bit> <r1> <u> <state> <q>`, `R <seed> <stream> <word 8개>`, `G <state> <T 15개>`.

## 검증 상태
- `make test`(model): 기존 50항목 + golden API 9항목(`tests/tg.c`: API의 단위 kernel을 `dfix_decode` trace와 값 단위로 대조, 셀 샘플러를 raw 난수 word와 대조) + 결정성 + 고정소수점 독립 Python 대조 12구성 + 벡터 재현(25개 파일 checksum 일치).
- 방향성 벡터의 기대값은 golden 하나가 만든 값이다. golden 자체의 근거는 1절의 외부 비교와 `numeric.md`의 독립 Python 구현 대조(`fixref.py`)다.
