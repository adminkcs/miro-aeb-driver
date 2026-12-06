--- 기본값(무음·조명 고정·블루·밝기 1단) 명령이 곰습이에서 먹는지 확인한다.
-- 순서대로 하나씩 보내고 sync 조회로 반영을 본 뒤, 소리·밝기·조명 모드를 원래 값으로 되돌린다.
-- (색은 원래 값이 'NotAssigned' 라 되돌릴 수 없어 블루로 남는다)
-- 전원·세기·타이머는 건드리지 않는다. 대상은 곰습이 고정(별습이는 시험 금지).
--
-- 직접 실행하지 말고 tools/defaults_check.sh 를 쓴다.

package.path = "./src/?.lua;./?.lua;" .. package.path
package.preload["st.json"] = function() return require "tests.json_stub" end

local miro_api = require "miro_api"

local config = dofile("src/local_config.lua")
local id, pw, aeb = os.getenv("MIRO_ID"), os.getenv("MIRO_PW"), os.getenv("AEB_ADDR")
local target = "곰습이"
local url = "http://" .. aeb .. "/api/forward?url=" .. config.api_url

local function transport(payload)
  local tmp = os.tmpname()
  os.execute("chmod 600 '" .. tmp .. "'")
  local fh = assert(io.open(tmp, "w")); fh:write(payload); fh:close()
  local p = io.popen("curl -sS -m 30 -X POST -H 'Content-Type: application/json' --data-binary @'"
    .. tmp .. "' -w '\\n%{http_code}' '" .. url .. "' 2>/dev/null")
  local out = p:read("a"); p:close(); os.remove(tmp)
  local body, code = out:match("^(.*)\n(%d+)$")
  code = tonumber(code)
  if not code or code == 0 then return nil, nil, "AEB 연결 실패" end
  return code, body
end

local client = miro_api.new { transport = transport, config = config, username = id, password = pw }
local function sleep(sec) os.execute("sleep " .. sec) end

local _, e = client:login()
if e then print("로그인 실패: " .. tostring(e.message)); os.exit(1) end
local serial
for s, info in pairs(assert(client:get_devices())) do
  if info.nickname == target then serial = s end
end
if not serial then print("대상 '" .. target .. "' 을 찾지 못함"); os.exit(1) end

local function read()
  local st = client:query({ serial }, true, 3000) or client:query({ serial }, false)
  return st and st[serial] or {}
end

local KEYS = { "Power", "Mute", "LightMode", "LightColor", "Brightness", "OptBrightness" }
local function show(title, s)
  local parts = {}
  for _, k in ipairs(KEYS) do parts[#parts + 1] = k .. "=" .. tostring(s[k]) end
  print(title .. ": " .. table.concat(parts, " · "))
end

local before = read()
show("시작 상태", before)

local DEFAULTS = {
  { Mute = "On" },
  { LightMode = "Fix" },
  { LightColor = "Blue" },
  { Brightness = 1 },
}

local all_ok = true
for _, cmd in ipairs(DEFAULTS) do
  local k, v = next(cmd)
  local r, err = client:execute(serial, cmd)
  if not r then
    print(string.format("  %s=%s 명령 거부: %s (코드 %s)", k, tostring(v), tostring(err.message), tostring(err.code)))
    all_ok = false
  else
    sleep(2)
    local now = read()
    local ok = tostring(now[k]) == tostring(v)
    all_ok = all_ok and ok
    print(string.format("  %s=%s 보냄 → 현재 %s %s", k, tostring(v), tostring(now[k]), ok and "✔" or "✘"))
  end
end
show("기본값 적용 후", read())

print("\n원래 값으로 되돌리기 (색은 블루로 남음)")
for _, cmd in ipairs({
  { Brightness = tonumber(before.Brightness) or 5 },
  { LightMode = before.LightMode or "Off" },
  { Mute = before.Mute or "Off" },
}) do
  client:execute(serial, cmd)
  sleep(1)
end
sleep(2)
show("복구 후", read())

print("\n결과: " .. (all_ok and "기본값 4가지 모두 적용됨" or "일부 적용 안 됨 (위 ✘ 확인)"))
