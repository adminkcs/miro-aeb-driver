#!/bin/bash
# 소리·밝기 제어 확인(값을 잠깐 바꿨다가 되돌림). 사용자가 터미널에서 직접 실행한다.
# 사용: tools/control_check.sh   (대상은 곰습이로 고정. 별습이는 시험하지 않는다)
set -euo pipefail
cd "$(dirname "$0")/.."

AEB_ADDR="${AEB_ADDR:-192.168.0.10:8088}"
read -r -p "미로 스마트홈 아이디: " MIRO_ID
read -r -s -p "미로 스마트홈 비밀번호: " MIRO_PW
echo
export MIRO_ID MIRO_PW AEB_ADDR
lua tools/control_check.lua
