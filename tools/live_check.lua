--- 실제 AEB·미로 서버로 드라이버의 API 코드(src/miro_api.lua)를 점검한다. 읽기 전용.
-- 허브 대신 이 PC 에서 curl 로 AEB 에 전달 요청을 보낸다. 경로는 허브와 같다.
--
-- 직접 실행하지 말고 tools/live_check.sh 를 쓴다(계정을 화면에 남기지 않고 입력받음).
-- 환경변수: MIRO_ID, MIRO_PW, AEB_ADDR(예: 192.168.0.10:8088)
--
-- 출력에는 모델·별명·상태값만 싣는다. 토큰·비밀번호·API 주소는 출력하지 않는다.

package.path = "./src/?.lua;./?.lua;" .. package.path
package.preload["st.json"] = function() return require "tests.json_stub" end

local json = require "st.json"
local miro_api = require "miro_api"
local hum = require "humidifier"

local ok_cfg, config = pcall(dofile, "src/local_config.lua")
if not ok_cfg then
  print("src/local_config.lua 가 없습니다. 먼저 python3 tools/gen_local_config.py 를 실행하세요.")
  os.exit(1)
end

local id, pw, aeb = os.getenv("MIRO_ID"), os.getenv("MIRO_PW"), os.getenv("AEB_ADDR")
if not id or id == "" or not pw or pw == "" or not aeb or aeb == "" then
  print("MIRO_ID, MIRO_PW, AEB_ADDR 환경변수가 필요합니다 (tools/live_check.sh 로 실행)")
  os.exit(1)
end

local url = "http://" .. aeb .. "/api/forward?url=" .. config.api_url

--- curl 로 보내는 전송. 본문(비밀번호 포함 가능)은 권한 600 임시 파일로 넘기고 바로 지운다.
local function transport(payload)
  local tmp = os.tmpname()
  os.execute("chmod 600 '" .. tmp .. "'")
  local fh = assert(io.open(tmp, "w")); fh:write(payload); fh:close()
  local errfile = os.tmpname()
  local cmd = "curl -sS -m 30 -X POST -H 'Content-Type: application/json' --data-binary @'" .. tmp
    .. "' -w '\\n%{http_code}' '" .. url .. "' 2>'" .. errfile .. "'"
  local t0 = os.time()
  local p = io.popen(cmd)
  local out = p:read("a")
  local _, _, rc = p:close()
  os.remove(tmp)
  local ef = io.open(errfile); local cerr = ef and ef:read("a") or ""; if ef then ef:close() end
  os.remove(errfile)
  local body, code = out:match("^(.*)\n(%d+)$")
  code = tonumber(code)
  if not code or code == 0 then
    -- curl 오류 문구에는 URL 이 들어갈 수 있어 주소 부분은 가린다.
    cerr = cerr:gsub("https?://%S+", "<주소>"):gsub("%s+$", "")
    return nil, nil, string.format("AEB 연결 실패 (curl 종료코드 %s, %d초, %s)",
      tostring(rc), os.time() - t0, cerr ~= "" and cerr or "메시지 없음")
  end
  return code, body
end

local client = miro_api.new {
  transport = transport, config = config, username = id, password = pw,
  log = { debug = function() end, info = function(m) print("  · " .. m) end, warn = print },
}

local function mask(serial)
  serial = tostring(serial)
  if #serial <= 4 then return "****" end
  return serial:sub(1, 2) .. string.rep("*", #serial - 4) .. serial:sub(-2)
end

print("1) 로그인")
local _, e = client:login()
if e then print("  실패: " .. tostring(e.message) .. " (" .. tostring(e.kind) .. ")"); os.exit(1) end

print("2) 기기 목록")
local devices, e2 = client:get_devices()
if not devices then print("  실패: " .. tostring(e2.message)); os.exit(1) end
local targets = {}
for serial, info in pairs(devices) do
  local supported = hum.is_supported(info.model)
  print(string.format("  - %s  모델 %s  별명 %s  %s", mask(serial), tostring(info.model),
    tostring(info.nickname), supported and "(드라이버 대상)" or "(대상 아님)"))
  if supported then targets[#targets + 1] = serial end
end
if #targets == 0 then print("  지원 모델(" .. "NR07, NR08" .. ") 가습기가 없습니다."); os.exit(0) end

print("2-1) 기기가 알려주는 기능 목록(feature) — 제어(Issue)·보고(Report) 여부")
for _, serial in ipairs(targets) do
  local info = devices[serial]
  print("  - " .. mask(serial) .. "  " .. tostring(info.model) .. "  " .. tostring(info.nickname))
  local feats = type(info.feature) == "table" and info.feature or {}
  local keys = {}
  for k in pairs(feats) do keys[#keys + 1] = k end
  table.sort(keys)
  if #keys == 0 then print("      (feature 없음)") end
  for _, k in ipairs(keys) do
    local f = feats[k]
    if type(f) == "table" then
      local extra = {}
      for fk, fv in pairs(f) do
        if fk ~= "type" and fk ~= "property" then
          extra[#extra + 1] = fk .. "=" .. (type(fv) == "table" and json.encode(fv) or tostring(fv))
        end
      end
      table.sort(extra)
      print(string.format("      %-24s type=%-10s property=%-14s %s", k, tostring(f.type),
        tostring(f.property), table.concat(extra, " ")))
    else
      print(string.format("      %-24s %s", k, tostring(f)))
    end
  end
end

local function show(states, title)
  print(title)
  for _, serial in ipairs(targets) do
    local s = states[serial] or {}
    local keys = {}
    for k in pairs(s) do keys[#keys + 1] = k end
    table.sort(keys)
    print("  - " .. mask(serial))
    for _, k in ipairs(keys) do
      local v = s[k]
      print(string.format("      %-24s %s", k, type(v) == "table" and json.encode(v) or tostring(v)))
    end
    local v = hum.to_values(s)
    print(string.format("      → 스마트싱스: 전원 %s · 모드 %s · 타이머 %s · 습도 %s · 온도 %s · 배터리 %s · 물 %s · 온라인 %s",
      tostring(v.switch), tostring(v.humidifierMode), tostring(v.timer), tostring(v.humidity),
      tostring(v.temperature), tostring(v.battery), tostring(v.water), tostring(v.online)))
  end
end

print("3) 상태 조회 (서버 캐시)")
local states, e3 = client:query(targets, false)
if not states then print("  실패: " .. tostring(e3.message)); os.exit(1) end
show(states, "   결과")

print("4) 상태 조회 (sync, 기기 깨우기 3초)")
local t0 = os.time()
local synced, e4 = client:query(targets, true, 3000)
if not synced then
  print("  실패: " .. tostring(e4.message) .. " (" .. tostring(e4.kind) .. ", 약 " .. (os.time() - t0) .. "초)")
  print("  sync 실패는 드라이버가 캐시 조회로 대신하므로 치명적이지 않습니다.")
else
  print("  성공 (약 " .. (os.time() - t0) .. "초)")
end

print("\n점검 완료: 로그인·목록·조회가 AEB 경유로 동작합니다. 제어는 하지 않았습니다.")
