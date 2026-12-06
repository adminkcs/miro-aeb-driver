#!/bin/bash
# 기본값(무음·조명 고정·블루·밝기 1단) 적용 확인. 대상은 곰습이 고정. 사용자가 직접 실행한다.
set -euo pipefail
cd "$(dirname "$0")/.."

AEB_ADDR="${AEB_ADDR:-192.168.0.10:8088}"
read -r -p "미로 스마트홈 아이디: " MIRO_ID
read -r -s -p "미로 스마트홈 비밀번호: " MIRO_PW
echo
export MIRO_ID MIRO_PW AEB_ADDR
lua tools/defaults_check.lua
