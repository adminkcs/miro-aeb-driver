--- 소리(Mute)·밝기(Brightness) 제어가 실제로 먹는지 확인한다.
-- 대상 가습기 하나에 값을 바꿔 보내고, sync 조회로 반영을 확인한 뒤 원래 값으로 되돌린다.
-- 전원·세기·타이머는 건드리지 않는다.
--
-- 직접 실행하지 말고 tools/control_check.sh 를 쓴다.
-- 환경변수: MIRO_ID, MIRO_PW, AEB_ADDR (대상은 곰습이 고정)

package.path = "./src/?.lua;./?.lua;" .. package.path
package.preload["st.json"] = function() return require "tests.json_stub" end

local miro_api = require "miro_api"

local config = dofile("src/local_config.lua")
local id, pw, aeb = os.getenv("MIRO_ID"), os.getenv("MIRO_PW"), os.getenv("AEB_ADDR")
-- 시험 대상은 곰습이로 고정한다(별습이는 사용 중이라 시험 금지).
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

local devices = assert(client:get_devices())
local serial
for s, info in pairs(devices) do
  if info.nickname == target then serial = s end
end
if not serial then print("대상 '" .. target .. "' 을 찾지 못함"); os.exit(1) end

local function read()
  local st = client:query({ serial }, true, 3000) or client:query({ serial }, false)
  return st and st[serial] or {}
end

local function try(attr, new_value, restore_value)
  print(string.format("\n[%s] %s → %s 시도", attr, tostring(restore_value), tostring(new_value)))
  local r, err = client:execute(serial, { [attr] = new_value })
  if not r then
    print("  명령 거부: " .. tostring(err.message) .. " (" .. tostring(err.kind) .. ", 코드 " .. tostring(err.code) .. ")")
    return false
  end
  sleep(3)
  local now = read()[attr]
  local ok = tostring(now) == tostring(new_value)
  print("  반영 확인: 현재 " .. tostring(now) .. (ok and "  ✔ 바뀜" or "  ✘ 안 바뀜"))
  local rr, rerr = client:execute(serial, { [attr] = restore_value })
  sleep(3)
  local back = read()[attr]
  print("  원래 값으로 복구: " .. (rr and "보냄" or ("실패 " .. tostring(rerr and rerr.message)))
    .. ", 현재 " .. tostring(back))
  return ok
end

local state = read()
print(string.format("대상 %s: 전원 %s · 소리(Mute) %s · 밝기(Brightness) %s · LightMode %s",
  target, tostring(state.Power), tostring(state.Mute), tostring(state.Brightness), tostring(state.LightMode)))

local mute_before = state.Mute or "Off"
local mute_ok = try("Mute", mute_before == "On" and "Off" or "On", mute_before)

local bright_before = tonumber(state.Brightness) or 5
local bright_new = (bright_before == 3) and 5 or 3
local bright_ok = try("Brightness", bright_new, bright_before)

print(string.format("\n결과: 소리 %s · 밝기 %s", mute_ok and "제어 가능" or "확인 안 됨",
  bright_ok and "제어 가능" or "확인 안 됨"))
