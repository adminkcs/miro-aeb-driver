# 설치·설정 가이드

미로(miroT) 가습기를 스마트싱스에 직접 붙여 쓰고 싶은 사람을 위한 안내서다.
처음 설치하는 순서대로 썼다. 동작 원리와 설계 근거는 [DESIGN.md](DESIGN.md), 기능 요약은 [README](../README.md) 를 본다.

> **비공식 드라이버다.** 미로·삼성과 관계없고, 미로가 서버 API 를 바꾸면 언제든 멈출 수 있다.
> 사용에 따른 책임은 쓰는 사람에게 있다. 공식 C2C 연동이 있다면 시험이 끝날 때까지 지우지 말고 같이 두자.

## 1. 어떻게 동작하나

```
스마트싱스 허브(이 드라이버) ──HTTP──▶ AEB(같은 공유기 안) ──HTTPS──▶ 미로 클라우드 ──▶ 가습기
```

- 미로 가습기는 공유기 안에서 열린 포트가 없고, 미로 서버에만 연결된다. 그래서 허브가 가습기에 직접 말을 걸 수 없다.
- 엣지 드라이버는 허브 밖 인터넷에 직접 나갈 수 없으므로, 같은 집 네트워크의 **AEB(EdgeBridge)** 가 요청을 대신 인터넷으로 전달한다.
- 가습기 IP 는 필요 없다. 필요한 것은 **AEB 의 주소**와 **미로 스마트홈 앱 계정**이다.

## 2. 준비물

| 항목 | 설명 |
| --- | --- |
| 스마트싱스 허브 | 엣지 드라이버를 지원하는 허브 (스테이션·Aeotec 허브·TV/모니터 내장 허브 등) |
| 미로 가습기 | 미로 스마트홈 앱에 등록돼 있어야 한다. 확인된 모델: **NR07, NR08** |
| AEB 를 띄울 기기 | 늘 켜져 있는 기기 하나: 안드로이드 폰·NAS·라즈베리파이·PC 등 (3장) |
| 작업용 PC | 드라이버를 빌드해 허브로 올릴 때만 필요. macOS·리눅스·윈도우(WSL) |
| PC 프로그램 | `git`, `python3`, `openssl`, SmartThings CLI. 시험을 돌리려면 `lua`(5.3 이상)·`curl` |

SmartThings CLI 설치 (둘 중 하나):

```bash
npm install -g @smartthings/cli
```

```bash
brew install smartthingscommunity/smartthings/smartthings
```

## 3. AEB(EdgeBridge) 준비

AEB 는 허브가 보낸 `POST /api/forward?url=<대상 주소>` 요청을 대상 주소로 그대로 전달해 주는 작은 서버다.
원본: [toddaustin07/edgebridge](https://github.com/toddaustin07/edgebridge). 아래 중 편한 방법 하나를 고른다.

| 방법 | 내용 |
| --- | --- |
| 안드로이드 앱 | 남는 안드로이드 폰에 EdgeBridge 앱을 설치하고 켜 둔다. 화면이 꺼져도 동작하게 배터리 최적화를 끈다 |
| 파이썬 스크립트 | 위 저장소의 `edgebridge.py` 를 PC·라즈베리파이에서 실행한다 |
| NAS Docker | 파이썬 스크립트를 컨테이너로 띄운다 (아래 예시) |

NAS Docker 예시 (`docker-compose.yml`, edgebridge 저장소를 받아 둔 폴더에서 실행):

```yaml
services:
  edgebridge:
    image: python:3-slim
    working_dir: /app
    volumes:
      - ./:/app
    command: python edgebridge.py
    network_mode: host      # 허브가 NAS 주소:8088 로 바로 들어오게
    restart: unless-stopped
```

- 기본 포트는 `8088` 이다. 바꿨다면 이후 설정에서도 같은 포트를 쓴다.
- **AEB 를 띄운 기기의 IP 를 공유기에서 고정(DHCP 예약)** 해 둔다. 바뀌면 드라이버가 끊긴다.
- 이 문서의 예시 주소는 `192.168.0.10:8088` 이다. 자기 환경의 주소로 바꿔 읽는다.
- AEB 는 집 안에서만 열어 둔다. 공유기 포트포워딩으로 밖에 노출하지 않는다(누구나 전달 요청을 보낼 수 있게 된다).

## 4. 소스 받기와 설정 파일 만들기

```bash
git clone https://github.com/adminkcs/miro-aeb-driver.git
```

```bash
cd miro-aeb-driver
```

```bash
python3 tools/gen_local_config.py
```

- `gen_local_config.py` 는 미로 API 주소와 암호화 키를 이 저장소에 두지 않기 위한 생성기다.
  실행할 때 공개 프로젝트 [miro_ha](https://github.com/ripe-avocado/miro_ha) 의 `const.py` 를 받아 값을 읽고,
  내 PC 전용 클라이언트 ID 를 만들어 암호화한 뒤 `src/local_config.lua` 를 만든다.
- 값은 화면에 나오지 않고, 파일은 권한 600 으로 만들어지며 `.gitignore` 대상이다. **이 파일은 커밋·공유하지 않는다.**
- 형식만 보고 싶으면 [src/local_config.example.lua](../src/local_config.example.lua) 를 본다(가짜 값).
- 이 파일이 없으면 드라이버는 설치돼도 "local_config.lua 가 없어 동작할 수 없음" 경고만 남기고 멈춘다.

## 5. 허브 없이 먼저 점검 (권장)

```bash
lua tests/run.lua
```

허브 없이 매핑·폴링·명령 흐름을 시험한다. 전부 "통과" 가 나와야 한다.

```bash
tools/live_check.sh 192.168.0.10:8088
```

내 AEB 와 미로 서버로 **로그인 → 기기 목록 → 상태 조회**만 해 본다(제어는 하지 않음).
아이디·비밀번호는 화면에 남지 않게 입력받는다. 모델·별명·상태값이 보이면 AEB 와 계정이 정상이다.

> `tools/control_check.*`, `tools/defaults_check.*` 는 만든 사람 집의 특정 가습기 별명으로 고정된 실기기 제어 시험이다.
> 쓰려면 스크립트 안의 `target` 을 내 가습기 별명으로 바꾸고, **실제로 켜고 끄는 시험**이라는 점을 알고 쓴다.

## 6. 허브에 설치

처음 한 번은 CLI 가 브라우저로 삼성 계정 로그인을 요청한다.

```bash
smartthings edge:channels:create
```

개인 채널을 만든다(이름 예: `my-miro`). 출력된 **채널 ID** 를 적어 둔다.

```bash
smartthings edge:channels:enroll
```

허브를 그 채널에 등록한다(허브 선택 화면이 나온다).

```bash
smartthings edge:drivers:package . --channel <채널ID> --hub <허브ID>
```

빌드 → 업로드 → 채널 배정 → 허브 설치를 한 번에 한다. 허브 ID 는 `smartthings devices` 목록의 허브 기기 ID 다.
옵션 없이 `package .` 만 하면 업로드만 되고, 그 뒤 `edge:channels:assign`·`edge:drivers:install` 을 따로 해도 된다.

설치 확인과 로그:

```bash
smartthings edge:drivers:installed
```

```bash
smartthings edge:drivers:logcat <드라이버ID>
```

> 내가 만든 채널 초대 링크를 남에게 주지 않는다. 패키지 안에는 내 `local_config.lua` 가 들어 있으므로,
> 다른 사람은 이 저장소를 받아 **각자 4~6장을 직접** 하는 것이 맞다.

## 7. 스마트싱스 앱에서 설정

1. 앱 → **기기 추가** → **주변 기기 검색**. "미로 계정 (AEB)" 기기가 하나 생긴다.
2. 그 기기 → 설정(⋮ → 설정)에서 입력한다.

   | 설정 | 예시 |
   | --- | --- |
   | AEB 주소 (IP:포트) | `192.168.0.10:8088` |
   | 미로 스마트홈 아이디 | 미로 앱 로그인 아이디 |
   | 미로 스마트홈 비밀번호 | 미로 앱 비밀번호 |
   | 상태 확인 주기(초) | 기본 10 (5~300) |

3. 저장하면 로그인하고 가습기마다 기기가 하나씩 생긴다(이름은 미로 앱 별명).
4. 나중에 미로 앱에 가습기를 더 등록했다면 계정 기기의 **새로고침**을 누른다.

## 8. 쓰기

가습기 기기에서 되는 것은 [README 4장](../README.md#4-가습기-기기에서-되는-것) 표에 있다. 요약:

- 전원, 가습 세기(약·중·강, NR07 은 자동도), 타이머(끔·1·4·8시간)
- NR07: 미로컨(리모컨)의 습도·온도·배터리
- NR08: 음소거, 조명(켜기·끄기, 밝기 5단, 색 12가지·순환), **켜질 때 기본값**(가습기 기기 설정)

### 자동화(루틴) 예시

| 하고 싶은 것 | 루틴 |
| --- | --- |
| 잘 때 조용히 | 조건: 매일 23:00 → 가습기 켜기, 세기 약, 타이머 8시간, 음소거 |
| 건조하면 켜기 (NR07) | 조건: 가습기 습도 40% 미만 → 가습기 켜기 |
| 다른 센서와 연동 | 조건: 다른 온습도 센서 습도 40% 미만 → 가습기 켜기 / 60% 이상 → 끄기 |
| 외출 시 끄기 | 조건: 모든 구성원 외출 → 가습기 끄기 |

- NR08 은 자체 습도 센서 값을 주지 않으므로 습도 조건에는 다른 온습도 센서를 쓴다.
- 리모컨·본체 버튼 조작은 10~30초 뒤 앱에 반영된다(폴링 방식).

## 9. 업데이트

```bash
git pull
```

```bash
lua tests/run.lua
```

```bash
smartthings edge:drivers:package . --channel <채널ID> --hub <허브ID>
```

허브가 새 버전을 받으면 기기는 그대로 두고 드라이버만 바뀐다. 프로파일(화면 항목)이 바뀐 경우에도 보통 자동 반영된다.

## 10. 문제 해결

| 증상 | 확인할 것 |
| --- | --- |
| 계정 기기가 안 생김 | 채널 등록·드라이버 설치 여부(`edge:drivers:installed`), 허브와 AEB 가 같은 네트워크인지 |
| 가습기 기기가 안 생김 | 설정의 AEB 주소·계정 확인 → logcat 에서 로그인 오류 확인, `tools/live_check.sh` 로 같은 값 시험 |
| 가습기가 오프라인 | AEB 기기가 꺼졌거나 IP 가 바뀜, 가습기 Wi-Fi 끊김(미로 앱에서도 오프라인인지 확인) |
| "local_config.lua 가 없어…" 로그 | 4장 생성기를 실행한 뒤 다시 `package` |
| 갑자기 전부 로그인 실패 | 미로 서버 API 변경 가능성. miro_ha 저장소 갱신을 확인하고 `python3 tools/gen_local_config.py --force` 후 재배포 |
| 조작이 늦게 반영 | 정상(10~30초). 상태 확인 주기를 줄이면 빨라지지만 요청이 늘어난다 |

로그를 공유해 도움을 받을 때는 아이디·토큰·주소 같은 값이 섞이지 않았는지 먼저 지운다.

## 11. 다른 모델 추가하기 (응용)

지금은 NR07·NR08 만 기기를 만든다. 다른 미로 모델을 붙이려면:

1. `tools/live_check.sh` 로 그 모델의 상태 속성 이름과 값(예: `Power`, `SteamLevel`)을 확인한다.
2. `profiles/` 에 그 모델에 맞는 프로파일을 추가한다(없는 기능은 capability 를 넣지 않는다).
3. `src/humidifier.lua` 맨 위 모델 표(`NR07 = { auto = true, profile = ... }`)에 모델과 프로파일을 추가하고, 값 체계가 다르면 매핑 함수를 고친다.
4. `tests/` 에 그 모델의 시험을 추가하고 `lua tests/run.lua` 로 확인한 뒤 배포한다.

미로 API 의 요청 형식은 [DESIGN.md 3장](DESIGN.md#3-미로-api-요약) 에 정리돼 있다.

## 12. 보안 메모

- 미로 비밀번호는 스마트싱스 기기 설정에 저장된다. 미로 계정에는 다른 서비스와 다른 비밀번호를 쓰는 것이 좋다.
- `src/local_config.lua`, SmartThings CLI 설정 파일(토큰 포함)은 저장소·이슈·채팅에 올리지 않는다.
- 이슈나 문서에 집 IP·기기 시리얼·계정을 쓰지 말고 `192.168.0.10`, `SERIAL-0001` 같은 예시 값으로 바꿔 쓴다.
