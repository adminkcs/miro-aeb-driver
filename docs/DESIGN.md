# 미로 가습기 엣지 드라이버 (AEB 경유) 설계

작성: 2026-12-06

## 1. 배경

- 미로 가습기 NR07 은 현재 스마트싱스에 C2C(클라우드 연동)로 붙어 있다.
- 집 LAN 점검 결과 가습기(예: 192.168.0.21, .22)는 TCP 포트도 mDNS 광고도 없다.
  기기가 미로 서버로 먼저 연결해 명령을 받는 클라우드 전용 구조라 **허브와 기기를 직접 연결할 수 없다.**
- 그래서 엣지 드라이버가 **AEB(Android EdgeBridge)** 를 거쳐 미로 클라우드 API 를 호출한다.
  엣지 드라이버는 허브 밖 인터넷에 직접 나갈 수 없기 때문이다.

```
SmartThings 허브 (이 드라이버, Lua)
   │  HTTP  POST http://<AEB>:8088/api/forward?url=<미로 API>
   ▼
AEB (같은 LAN, EdgeBridge 프로토콜)
   │  HTTPS
   ▼
미로 클라우드 (miroT v2, 비공식 API) ──── 가습기
```

## 2. 참고 자료

- 미로 API: [ripe-avocado/miro_ha](https://github.com/ripe-avocado/miro_ha) (MIT, 비공식, NR07 실기기 검증)
- 전달 서버 프로토콜: [toddaustin07/edgebridge](https://github.com/toddaustin07/edgebridge)
  - `POST /api/forward?url=<대상 URL>` 의 본문과 헤더를 그대로 전달한다.
  - 대상이 200 을 주면 본문을 돌려주고, 아니면 **같은 상태 코드에 빈 본문**을 돌려준다.
  - 전달 시간 제한은 원본 기본 5초다.

## 3. 미로 API 요약

| 기능 | type / sub_type | 비고 |
| --- | --- | --- |
| 로그인 | `account` / `login` | 아이디, 비밀번호, `auth_param`(클라이언트 ID) → `access_token` |
| 토큰 갱신 | `account` / `update_access_token` | 실패하면 재로그인 |
| 기기 목록 | `account` / `device_list` | serial → {model, nickname, feature …} |
| 상태 조회 | `device` / `query` | `sync=true` 면 기기에 보고 지시(느림). 평소엔 서버 캐시만 읽는다 |
| 제어 | `device` / `execute` | `{serial: [{속성: 값}]}`. 한 번에 하나씩 보낸다 |

- 모든 요청은 같은 엔드포인트에 JSON 봉투를 POST 한다.
- 봉투의 `opt.device_id` 는 클라이언트 ID 를 AES-256-CBC 로 암호화한 값이다.
- 오류 코드 -120, -121 은 토큰 만료다.

### 비밀값 처리

API 주소와 암호화 키는 miro_ha 소스에 공개돼 있다. 그래도 **이 저장소에는 넣지 않는다.**

- `tools/gen_local_config.py` 가 실행 시점에 miro_ha 의 `const.py` 를 내려받아 값을 읽는다.
- 그 자리에서 클라이언트 ID 를 만들고 암호화(openssl)까지 끝낸 뒤 `src/local_config.lua` 를 생성한다.
- 이 파일은 `.gitignore` 대상이며 값을 화면에 출력하지 않는다.
- 그래서 드라이버(Lua)에는 AES 구현이 필요 없다. 미리 암호화한 값을 그대로 쓴다.

## 4. 스마트싱스 기기 구성

### 4.1 미로 계정 기기 (부모, LAN 형식)

기기 찾기(스캔)를 하면 1개 생긴다. 설정 화면에서 아래 값을 넣는다.

| 설정 | 설명 |
| --- | --- |
| `bridgeAddr` | AEB 주소 `IP:포트` (예: 192.168.0.x:8088) |
| `miroId` / `miroPassword` | 미로 스마트홈 앱 계정 |
| `pollInterval` | 상태 확인 주기(초, 기본 10, 5~300) |

설정이 저장되면 로그인하고, 기기 목록을 읽어 가습기마다 자식 기기를 만든다.
capability: `refresh`(누르면 기기 목록 다시 읽기와 상태 갱신).

### 4.2 가습기 기기 (자식, EDGE_CHILD)

`parent_assigned_child_key` = 미로 serial. **NR07, NR08** 을 만든다(2026-12-06 실계정 확인: 집 가습기 2대는 NR08).
NR08 은 miro_ha 정의에 `OperationMode` 가 없어 자동 모드를 막고, 세기 변경 때 수동 전환 명령을 보내지 않는다.
NR08 실기기 feature(2026-12-06): Power·SteamLevel·Timer·Mute·Brightness(1~5)·LightMode·LightColor 제어, EmptyWater·Connectivity·TimerRemainMinute 보고.
습도·온도·배터리(미로컨)가 없어 프로파일 `miro-humidifier-nr08` 을 따로 쓴다. 다른 모델은 값 체계를 확인한 뒤 추가한다.
NR08 의 소리·조명은 `audioMute`(main) 와 `light` 컴포넌트(아래 4.3)로 노출한다.

| capability | 미로 속성 | 매핑 |
| --- | --- | --- |
| `switch` | `Power` | on ↔ "On", off ↔ "Off" |
| `humidifierMode` | `OperationMode` + `SteamLevel` | auto ↔ Auto / low·medium·high ↔ Manual + Low·Mid·High |
| `mode` | `Timer` | "타이머 끔"·"1시간"·"4시간"·"8시간" ↔ 0·1·4·8 |
| `relativeHumidityMeasurement` | `Humidity` | 미로컨(리모컨) 측정값. "--" 면 갱신하지 않음 |
| `temperatureMeasurement` | `Temperature` | 위와 같음 |
| `battery` | `BatteryGauge` | **미로컨 배터리** (본체 아님) |
| `waterSensor` | `EmptyWater` | 물 부족 → `dry`, 정상 → `wet` |
| `refresh` | - | 기기를 깨워(sync) 조회 |

- low·medium·high 를 고르면 `OperationMode=Manual` 을 먼저 보내고 이어서 `SteamLevel` 을 보낸다.
- `Connectivity=false` 면 기기를 offline 으로 표시한다.
- `waterSensor` 는 "물이 감지됐는가"라서 물 부족 알림과 의미가 반대다. 표준 capability 중 가장 가까운 것을 골랐다.
  헷갈리면 이후 사용자 정의 capability 로 바꾼다(SmartThings CLI 로그인 필요).

### 4.3 NR08 소리·조명·켜질 때 기본값

값은 곰습이 실기기 제어(Mute·Brightness)와 미로 앱 UI 메타데이터 0.1.28 의 NR08 자동화 정의(LightMode·LightColor)로 확인했다(2026-12-06).

| 컴포넌트 / capability | 미로 속성 | 매핑 |
| --- | --- | --- |
| main `audioMute` | `Mute` | muted ↔ "On", unmuted ↔ "Off" |
| light `switch` | `LightMode` | off ↔ "Off", on ↔ "Fix"/"Cycle". 켤 때는 기본 모드·색으로 켠다 |
| light `switchLevel` | `Brightness` 1~5 | 20·40·60·80·100%. 0% 는 `LightMode=Off` (미로 앱 슬라이더 0칸과 같음) |
| light `mode` | `LightMode`·`LightColor` | "순환 모드" ↔ Cycle, 색 라벨 12개 ↔ Fix + 색 값 |

색 값: IceWhite·YellowWhite·Lime·LightGreen·DawnBlue·EmeraldGreen·Blue·LilacMagenta·CherryBlossom·PinkWhite·GrapeFruit·Candle.

**켜질 때 기본값**: 가습기 기기 설정(preferences)에 가습기마다 저장한다(`defaultsEnabled`·`defaultMute`·`defaultBrightness`·`defaultLightMode`·`defaultColor`).

- 켜짐 감지: 폴링에서 Power Off→On 을 보았을 때, 또는 드라이버가 직접 켰을 때. 2초 뒤 보낸다(켜진 직후 명령 유실 방지).
- 보낼 때의 현재 상태와 같은 값은 빼고 보낸다.
- 0단이면 `LightMode=Off` 를 먼저, 이어서 `Mute` 만 보낸다. **색 명령은 보내지 않는다.** 꺼진 조명에 색을 지정하면 그 색으로 켜져서 블루로 잠깐 켜졌다 꺼지는 현상이 있었다(2026-12-06 곰습이).
- 1~5단이면 Mute → LightMode(Fix/Cycle) → LightColor(고정일 때) → Brightness 순서.
- 기기는 꺼질 때의 조명 상태를 기억한다(미로 앱과 같음). 조명을 끈 채로 끄면 다음에 켤 때 보낼 명령이 없다.

## 5. 폴링

miro_ha 의 실측을 그대로 따른다.

- 평소에는 서버 캐시만 읽는다. 기기는 조작이 생기면 몇 초 안에 스스로 상태를 올린다.
- 60초마다 한 번 `sync` 조회로 기기를 깨운다. 온습도와 배터리를 새로 받기 위해서다.
  실패하면 캐시 조회로 대신한다.
- 전부 꺼져 있으면 주기를 20초 이상으로 늦춘다.
- 제어 직후에는 화면을 먼저 바꾸고(낙관적 반영), 1.5초 뒤 sync 조회로 확정한다.
- 조회가 3번 연속 실패하면 가습기를 offline 으로 바꾼다.

## 6. 알려진 한계

- 비공식 API 라 미로가 바꾸면 언제든 멈출 수 있다.
- 미로 계정 비밀번호가 스마트싱스 기기 설정에 저장된다.
- AEB(폰·TV·NAS)가 꺼지면 동작하지 않는다.
- AEB 에 따라 200 이 아닌 응답의 본문 처리가 다르다. NAS 의 AEB 는 오류 본문을 상태 코드(예: 400)와 함께 그대로 넘기므로 JSON 본문이 있으면 해석하고, 본문이 없으면 한 번 재로그인 후 재시도한다.
- 조명이 켜진 채로 가습기를 껐다면, 다음에 켤 때 기본값(조명 끔)이 들어가기까지 약 2초간 조명이 켜져 보인다.
- 비밀번호는 NFKD 정규화를 하지 않는다. 영문·숫자·기호 비밀번호는 영향이 없다.
- 리모컨 조작이 반영되기까지 10~30초가 걸린다(미로 서버에 변경 알림 기능이 없음).

## 7. 파일 구성

```
config.yml                      드라이버 정의
profiles/miro-account.yml       부모(계정) 기기 프로파일·설정
profiles/miro-humidifier.yml    가습기 프로파일 (NR07)
profiles/miro-humidifier-nr08.yml  NR08 프로파일 (소리·조명 컴포넌트, 켜질 때 기본값 설정)
src/init.lua                    드라이버 수명 주기, 폴링, capability 처리
src/miro_api.lua                미로 API 클라이언트 (AEB 전달, 토큰 갱신)
src/humidifier.lua              미로 상태 ↔ capability 매핑 (순수 함수)
src/local_config.lua            생성 파일 (git 제외)
src/local_config.example.lua    형식 예시
tools/gen_local_config.py       local_config.lua 생성기
tools/live_check.*              실서버 조회 점검 (읽기 전용)
tools/control_check.*           소리·밝기 제어 점검 (곰습이 전용, 원래 값 복구)
tools/defaults_check.*          기본값 순서 점검 (곰습이 전용)
tests/                          순수 Lua 단위 시험 (허브 없이 실행)
```
