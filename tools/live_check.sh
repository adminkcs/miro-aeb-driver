#!/bin/bash
# 실제 AEB·미로 서버 점검(읽기 전용). 사용자가 터미널에서 직접 실행한다.
# 미로 계정은 화면에 표시되지 않게 입력받아 이 프로세스 안에서만 쓴다.
#
# 사용: tools/live_check.sh [AEB주소]   (기본 192.168.0.10:8088)
set -euo pipefail
cd "$(dirname "$0")/.."

AEB_ADDR="${1:-192.168.0.10:8088}"
read -r -p "미로 스마트홈 아이디: " MIRO_ID
read -r -s -p "미로 스마트홈 비밀번호: " MIRO_PW
echo
export MIRO_ID MIRO_PW AEB_ADDR
lua tools/live_check.lua
