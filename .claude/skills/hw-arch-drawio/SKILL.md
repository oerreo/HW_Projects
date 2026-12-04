---
name: hw-arch-drawio
description: Use when drawing a hardware architecture or block diagram in draw.io (RTL or HLS design): a top page with modules, ports and data/control arrows, plus one page per module for its internal process. 예: "아키텍처 그려줘", "block diagram draw.io로", "모듈별 구조도", "in/out port 그림". cycle 단위 pipeline 그림은 `hls-pipeline-drawio`를 쓴다.
---

# hw-arch-drawio

하드웨어 설계의 architecture / block diagram을 `.drawio`로 만든다. 그림은 Python 생성 스크립트(spec)로 만들고, 고칠 때는 spec을 고쳐 다시 생성한다. `.drawio`를 손으로 편집하지 않는다.

pipeline(블록, 기능, cycle 단위)은 이 스킬이 아니라 `hls-pipeline-drawio`(`~/.claude/skills/hls-pipeline-drawio/`)로 그린다. 두 그림은 한 프로젝트에서 짝을 이룬다.

## 산출물 (프로젝트당 2개, 2026-12-04 사용자 결정)

```
<project>/docs/diagrams/
  architecture.drawio        이 스킬. 페이지 1 = 전체, 2.. = 모듈별 세부
  pipeline.drawio            hls-pipeline-drawio. 블록 / 기능 / cycle 단위
  svg/architecture_p<N>.svg  페이지별 내보내기 (함께 커밋)
  svg/pipeline_p<N>.svg
  gen/arch.py                architecture spec (생성 스크립트)
  gen/pipe.py                pipeline spec
```

- `architecture.drawio`의 페이지 순서: `1 top`(전체 구조), 이후 계층 위에서 아래로 모듈마다 한 페이지(`2 <module>`, `3 <module>` ...). IP가 여러 개인 시스템 프로젝트는 `1 system`, IP top들, 그 아래 모듈 순서.
- 모듈별 페이지는 그 모듈의 **내부 프로세스**를 그린다: 하위 블록 또는 연산 단계, 내부 레지스터와 메모리, 그 사이의 data와 control. 인스턴스만 있는 wrapper는 top 페이지로 충분하므로 따로 만들지 않는다.

## 형식 (고정)

### 블록: 종류로 색을 정한다 (모든 페이지에서 같게)
| kind | 대상 | 모양과 색 |
|---|---|---|
| `ctrl` | FSM, 컨트롤러, 스케줄러, counter | 주황 `#ffe6cc`, 모서리 둥근 사각형 |
| `dp` | datapath, 산술, 변환 | 파랑 `#dae8fc`, 사각형 |
| `mem` | RAM, ROM, FIFO, 레지스터 파일, DDR | 초록 `#d5e8d4`, **원통** |
| `bus` | bus 인터페이스, 프로토콜 엔진, CSR | 보라 `#e1d5e7`, 사각형 |
| `ext` | 설계 밖(PS, host, 다른 IP) | 회색 `#f5f5f5`, 사각형 |
| `grp` | 모듈 경계 | 채움 없음, 점선 테두리, 이름은 위쪽 굵게 |
| `note` | 주석(식, 조건, 출처) | 연노랑 메모 |

한 블록에 control과 datapath가 섞여 있으면 품질을 좌우하는 쪽으로 정하고, 세부 페이지에서 나눠 그린다.

### 선: 종류로 굵기와 모양을 정한다
| kind | 대상 | 모양 |
|---|---|---|
| `data` | payload data(연산 대상 값, stream data, 메모리 data) | **굵은 실선**(3 px) |
| `ctrl` | control: valid/ready, start, enable, 주소, 선택, 설정 | 얇은 실선(1 px) |
| `status` | status, flag, 오류, interrupt, sideband, 선택적 경로 | 얇은 **점선** |

- 화살표 방향 = 신호 방향. 양방향 bus(AXI처럼 요청과 응답이 묶인 것)는 `both=True`로 양끝 화살표 하나.
- 모든 화살표에 라벨을 단다: 신호 또는 bundle 이름, data는 비트폭 `[W]`(parameter면 `[P*W_A]`처럼 식 그대로, 기본값이 있으면 `[P*W_A = 1024]`).
- **port**: 모듈 경계를 넘는 입출력은 `port()`로 경계에서 바깥으로 나가는(또는 들어오는) 화살표와 port 이름을 그린다. 이름은 RTL 그대로(`_i`, `_o` 포함).

### 배치
- data는 왼쪽에서 오른쪽으로 흐르게 둔다. control은 위에서 아래로(컨트롤러를 datapath 위에), 메모리는 쓰는 블록의 위나 아래에 둔다.
- 외부(`ext`, DDR)는 왼쪽 바깥, 출력 쪽 외부는 오른쪽 바깥.
- 블록 크기 기본 130 x 70, 블록 사이 간격 60 이상(라벨이 들어갈 자리). 격자 10 단위.
- 페이지마다 제목(모듈 이름과 그림 종류), 한 줄 설명(출처 파일과 commit, parameter 기준), 오른쪽에 `legend()`를 둔다.
- 선이 블록을 가로지르거나 라벨이 겹치면 `pts`(경유점), `sf`/`tf`(변 위의 위치), `lpos`/`ldy`(라벨 위치)로 고친다.

### 내용
- 이름, 비트폭, latency, 메모리 크기는 **RTL(또는 HLS 소스와 리포트)에서 직접 확인한 것만** 적는다. 확인하지 않은 구조는 그리지 않는다. 계획 단계 그림은 제목에 `(plan)`을 붙인다.
- 식별자와 페이지 제목, 설명은 영어. 라벨은 HTML(`<br>` 줄바꿈, 글자 `<` `>`는 `&lt;` `&gt;`).
- 수치의 종류를 구분한다: 측정값은 출처(run, report), 계산값은 `[calc]`, 추정은 `[est]`.

## 도구 (`<skill dir>/`)

| 파일 | 역할 |
|---|---|
| `scripts/drawio_arch.py` | 그리기 라이브러리: `Page(name, title, note)`, `box()`, `group()`, `edge()`, `port()`, `note()`, `text()`, `legend()`, `write()` |
| `scripts/export_pages.py <file.drawio> <out dir> [--fmt svg\|png] [--pages 1,3]` | 페이지별 내보내기. png는 확인용(긴 변 2000 px 이하로 배율 자동), svg는 커밋용 |
| `scripts/drawio_pipe.py` | pipeline 그리기 라이브러리. `hls-pipeline-drawio`의 것과 API가 같고 색 이름을 일반화(`ctrl`, `dp`, `mem`, `bus`, `ext`, `c1`..`c6`, `io`, `hs`), `Page(name, title, note)`와 `cycle_section(..., c0=1)` 추가. RTL 설계의 pipeline은 c-step 대신 pipeline register 단을 한 칸으로 그린다 |
| `examples/example_arch.py <out.drawio>` | 2쪽짜리 예제 spec. 새 그림은 이 파일을 복사해 시작한다 |

```python
p = Page('1 top', 'acc_top: architecture', 'Source: rtl/acc_top.sv @ abc1234')
g   = p.group(240, 80, 760, 400, 'acc_top')          # 경계를 먼저 그린다
ctl = p.box(480, 140, 130, 70, 'ctrl<br>call FSM', 'ctrl')
ram = p.box(680, 230, 110, 80, 'buffer<br>1024 x 16', 'mem')
p.edge(core, ram, 'wdata [16]', 'data', s='t', t='l')   # s, t: 'l' 'r' 't' 'b'
p.edge(ctl, csr, 'done, err', 'status', s='b', t='b', pts=[(519, 250), (371, 250)])
p.port(g, 'clk, rst_n', 't', 0.1, 'ctrl')              # 입력 port
p.port(g, 'irq_o', 'r', 0.2, 'status', out=True)       # 출력 port
p.legend(1060, 80)
```

draw.io CLI는 `drawio-cli`(`~/bin/drawio-cli`, headless 래퍼)를 쓴다. 없으면 `hls-pipeline-drawio`의 "draw.io CLI" 절대로 만든다. 페이지 번호는 1부터.

## 작업 순서

1. **구조 파악**: top부터 인스턴스 목록과 port, parameter를 읽는다(`grep -n 'u_[a-z0-9_]* *('`, 모듈 header). 계층 문서(`docs/spec/hierarchy.md` 등)가 있으면 그것과 RTL을 대조한다.
2. **페이지 목록을 먼저 정한다**: top 1쪽 + 내부 프로세스가 있는 모듈마다 1쪽. 목록을 spec 파일 docstring에 적는다.
3. **spec 작성**: `examples/example_arch.py`를 `<project>/docs/diagrams/gen/arch.py`로 복사해 채운다. 라이브러리는 `sys.path`에 스킬의 `scripts/`를 넣어 import한다(저장소에 스킬 사본이 있으면 그쪽 상대 경로를 쓴다. 절대 경로를 spec에 박지 않는다).
4. **생성**: `python3 gen/arch.py ../architecture.drawio`(`write()`가 XML을 검증한다).
5. **렌더링 확인(필수)**: `export_pages.py architecture.drawio <scratchpad>/render`로 모든 페이지를 PNG로 뽑아 Read로 연다. 볼 것: 블록이나 라벨의 겹침, 잘린 텍스트, 블록을 가로지르는 선, 떨어진 화살표, 방향, 굵기와 점선이 규칙대로인지, legend. 문제가 있으면 spec을 고쳐 다시 생성한다. PNG는 커밋하지 않는다.
6. **SVG 내보내기**: `export_pages.py architecture.drawio svg --fmt svg`.
7. **대조**: 그림의 모든 블록과 port 이름을 RTL에서 다시 찾는다(`grep`). 없는 이름이 있으면 그림이 틀린 것이다.
8. 커밋: `.drawio`, `svg/`, `gen/*.py`를 같은 커밋에. RTL이 바뀌면 그림도 같은 커밋에서 고친다.

## 주의

- 선이 교차하면 자동으로 arc(jump)로 그려진다. 그래도 교차가 많으면 배치를 바꾼다.
- `group(..., align='left')`: 위쪽에 port가 있으면 모듈 이름을 왼쪽에 둔다.
- `port(..., to=(x, y), pts=[...])`: 안쪽 블록의 port를 바깥 경계 밖까지 끌어낼 때. `pts`는 입력이든 출력이든 **블록에서 바깥 방향 순서**로 적는다.
- 라벨에 `<name>`을 그대로 쓰면 HTML 태그로 읽혀 사라진다(`write()`가 경고한다). `&lt;name&gt;`으로 쓴다.
- SVG는 폰트를 넣지 않고 내보낸다(`export_pages.py`가 처리. 넣으면 페이지당 0.5~2 MB).
- 한 페이지의 블록은 15개 안팎까지. 넘으면 모듈 페이지로 내린다.
- 같은 신호를 두 페이지에 그릴 때 이름과 폭이 같아야 한다(top 페이지의 화살표 = 모듈 페이지의 port).
- 회사 프로젝트의 그림을 개인 저장소로, 또는 그 반대로 옮기지 않는다. 스킬과 라이브러리만 공용이다.
