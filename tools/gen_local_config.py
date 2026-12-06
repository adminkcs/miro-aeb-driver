#!/usr/bin/env python3
"""src/local_config.lua 생성기.

미로 API 주소·암호화 키는 이 저장소에 두지 않는다. 실행할 때 miro_ha 의
const.py 를 내려받아 값을 읽고, 클라이언트 ID 를 만들어 암호화까지 끝낸 뒤
드라이버가 쓸 값만 src/local_config.lua 에 쓴다.

- 값은 화면에 출력하지 않는다.
- 생성 파일은 .gitignore 대상이며 권한 600 으로 만든다.
- 이미 있으면 덮어쓰지 않는다(--force 로 강제). 덮어쓰면 클라이언트 ID 가
  바뀌므로 드라이버가 다음 요청에서 다시 로그인한다.

사용: python3 tools/gen_local_config.py [--ref main] [--force]
필요: python3 (표준 라이브러리만), openssl
"""

from __future__ import annotations

import argparse
import ast
import json
import os
import subprocess
import sys
import urllib.request
import uuid
from pathlib import Path

REPO_RAW = "https://raw.githubusercontent.com/ripe-avocado/miro_ha/{ref}/custom_components/mirot/const.py"
NEEDED = ("API_URL", "AES_KEY", "AES_IV", "APP_VERSION", "UI_VERSION")
OUT = Path(__file__).resolve().parent.parent / "src" / "local_config.lua"


def fetch_constants(ref: str) -> dict:
    """const.py 를 내려받아 필요한 상수만 안전하게(literal_eval) 읽는다."""
    url = REPO_RAW.format(ref=ref)
    with urllib.request.urlopen(url, timeout=20) as resp:
        source = resp.read().decode("utf-8")

    found: dict = {}
    for node in ast.parse(source).body:
        if isinstance(node, ast.AnnAssign) and isinstance(node.target, ast.Name):
            name, value = node.target.id, node.value
        elif isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
            name, value = node.targets[0].id, node.value
        else:
            continue
        if name in NEEDED and value is not None:
            found[name] = ast.literal_eval(value)

    missing = [n for n in NEEDED if n not in found]
    if missing:
        raise SystemExit(f"miro_ha const.py 에서 상수를 찾지 못했습니다: {', '.join(missing)} (구조가 바뀌었을 수 있음)")
    return found


def aes_encode(plain: str, key: bytes, iv: bytes) -> str:
    """miro_ha api._aes_encode 와 같은 결과(AES-256-CBC, PKCS7, base64)."""
    if len(key) != 32 or len(iv) != 16:
        raise SystemExit("키 또는 IV 길이가 예상과 다릅니다 (miro_ha 변경 여부 확인 필요)")
    result = subprocess.run(
        ["openssl", "enc", "-aes-256-cbc", "-K", key.hex(), "-iv", iv.hex(), "-a", "-A"],
        input=plain.encode(),
        capture_output=True,
        check=True,
    )
    return result.stdout.decode().strip()


def lua_str(value: str) -> str:
    # ASCII 문자열이면 JSON 문자열 표기가 곧 올바른 Lua 문자열 표기다.
    if not value.isascii():
        raise SystemExit("ASCII 가 아닌 값이 있어 생성을 중단합니다")
    return json.dumps(value)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--ref", default="main", help="miro_ha 브랜치·태그·커밋 (기본 main)")
    parser.add_argument("--force", action="store_true", help="기존 파일 덮어쓰기")
    args = parser.parse_args()

    if OUT.exists() and not args.force:
        print(f"이미 있습니다: {OUT} (다시 만들려면 --force)")
        return 0

    consts = fetch_constants(args.ref)
    client_id = uuid.uuid4().hex[:16]
    device_id = aes_encode(client_id, consts["AES_KEY"], consts["AES_IV"])

    body = (
        "-- tools/gen_local_config.py 가 만든 파일. 저장소에 올리지 않는다.\n"
        "return {\n"
        f"  api_url = {lua_str(consts['API_URL'])},\n"
        f"  client_id = {lua_str(client_id)},\n"
        f"  device_id = {lua_str(device_id)},\n"
        f"  app_version = {lua_str(consts['APP_VERSION'])},\n"
        f"  ui_version = {lua_str(consts['UI_VERSION'])},\n"
        "}\n"
    )

    OUT.parent.mkdir(parents=True, exist_ok=True)
    fd = os.open(OUT, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        fh.write(body)
    os.chmod(OUT, 0o600)

    print(f"생성 완료: {OUT} (값은 출력하지 않음, miro_ha ref={args.ref})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
