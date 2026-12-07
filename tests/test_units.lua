--- 매핑(humidifier.lua)과 API 클라이언트(miro_api.lua) 단위 시험.
-- 실행: lua tests/run.lua

local T = require "tests.tiny"
local json = require "st.json"
local hum = require "humidifier"
local miro_api = require "miro_api"

local CONFIG = {
  api_url = "https://example.invalid/api", client_id = "cid0123456789abc",
  device_id = "ENC==", app_version = "9.9.9", ui_version = "1.2.3",
}

---------------------------------------------------------------- humidifier
T.case("to_values: 수동 중간 세기, 미로컨 값", function()
  local v = hum.to_values {
    Power = "On", OperationMode = "Manual", SteamLevel = "Mid", Timer = 4,
    Humidity = "45", Temperature = "22.5", BatteryGauge = "80", EmptyWater = "Off",
    Connectivity = true,
  }
  T.eq(v.online, true); T.eq(v.switch, "on"); T.eq(v.humidifierMode, "medium")
  T.eq(v.timer, "4시간"); T.eq(v.humidity, 45); T.eq(v.temperature, 22.5)
  T.eq(v.battery, 80); T.eq(v.water, nil, "물 감지는 노출하지 않는다")
end)

T.case("to_values: 자동 모드, 물 부족, '--' 값", function()
  local v = hum.to_values {
    Power = "On", OperationMode = "Auto", SteamLevel = "Low",
    Humidity = "--", Temperature = "--", BatteryGauge = "--", EmptyWater = "On",
  }
  T.eq(v.humidifierMode, "auto"); T.eq(v.water, nil)
  T.eq(v.humidity, nil); T.eq(v.temperature, nil); T.eq(v.battery, nil)
  T.eq(v.online, true, "Connectivity 를 안 보내면 온라인으로 본다")
end)

T.case("to_values: 오프라인", function()
  local v = hum.to_values { Connectivity = false, Power = "Off" }
  T.eq(v.online, false); T.eq(v.switch, "off")
end)

T.case("commands_for_mode: 꺼진 자동 상태에서 high", function()
  local cmds = hum.commands_for_mode("high", { Power = "Off", OperationMode = "Auto" })
  T.same(cmds, { { Power = "On" }, { OperationMode = "Manual" }, { SteamLevel = "High" } })
end)

T.case("commands_for_mode: 켜진 수동 상태에서 low 는 세기만", function()
  local cmds = hum.commands_for_mode("low", { Power = "On", OperationMode = "Manual" })
  T.same(cmds, { { SteamLevel = "Low" } })
end)

T.case("commands_for_mode: auto / 잘못된 값", function()
  T.same(hum.commands_for_mode("auto", { Power = "On" }), { { OperationMode = "Auto" } })
  local cmds, e = hum.commands_for_mode("turbo", {})
  T.eq(cmds, nil); T.ok(e)
end)

T.case("타이머 라벨 ↔ 값", function()
  T.same(hum.timer_labels(), { "타이머 끔", "1시간", "4시간", "8시간" })
  T.same(hum.commands_for_timer("8시간"), { { Timer = 8 } })
  T.eq(hum.timer_label("1"), "1시간")
  T.eq(hum.commands_for_timer("2시간"), nil)
end)

T.case("apply_command: 전원 켜면 세기 Low", function()
  local s = hum.apply_command({ Power = "Off", SteamLevel = "Off" }, { Power = "On" })
  T.eq(s.SteamLevel, "Low")
  s = hum.apply_command({ Power = "Off", SteamLevel = "High" }, { Power = "On" })
  T.eq(s.SteamLevel, "High", "이미 세기가 있으면 유지")
end)

T.case("NR08: 자동 모드 없음, 세기만 바꿀 때 OperationMode 를 보내지 않음", function()
  local spec = hum.spec("NR08")
  local cmds, e = hum.commands_for_mode("auto", { Power = "On" }, spec)
  T.eq(cmds, nil); T.ok(e)
  T.same(hum.commands_for_mode("high", { Power = "Off" }, spec), { { Power = "On" }, { SteamLevel = "High" } })
  T.same(hum.commands_for_mode("low", { Power = "On" }, spec), { { SteamLevel = "Low" } })
  T.eq(hum.to_values({ Power = "On", SteamLevel = "Mid" }).humidifierMode, "medium")
end)

T.case("조명 값 매핑: 밝기 ↔ %, 색·순환 라벨", function()
  T.eq(hum.level_for_brightness(1), 20); T.eq(hum.level_for_brightness("5"), 100)
  T.eq(hum.level_for_brightness(0), nil)
  T.eq(hum.brightness_for_level(0), 0); T.eq(hum.brightness_for_level(1), 1)
  T.eq(hum.brightness_for_level(29), 1); T.eq(hum.brightness_for_level(30), 2)
  T.eq(hum.brightness_for_level(100), 5)
  local v = hum.light_values { Mute = "On", LightMode = "Fix", LightColor = "Blue", Brightness = 1 }
  T.same(v, { mute = "muted", light_switch = "on", light_level = 20, light_mode = "블루" })
  v = hum.light_values { LightMode = "Cycle", LightColor = "Blue" }
  T.eq(v.light_mode, "순환 모드")
  T.eq(#hum.light_mode_labels(), 13)
  local cmds, e = hum.commands_for_light_mode("보라")
  T.eq(cmds, nil); T.ok(e)
end)

T.case("기본값: 설정 → 명령 (0단이면 색 명령 없이 조명 끔, 같은 값은 생략)", function()
  local d = hum.defaults_from_prefs { defaultsEnabled = true, defaultMute = "on",
    defaultBrightness = "0", defaultLightMode = "Fix", defaultColor = "Blue" }
  T.same(hum.default_commands(d), { { LightMode = "Off" }, { Mute = "On" } })
  -- 켜질 때 조명이 켜져 있으면 끄기만, 색은 건드리지 않는다(블루로 깜빡임 방지)
  T.same(hum.default_commands(d, { LightMode = "Fix", LightColor = "Lime", Mute = "On" }), { { LightMode = "Off" } })
  -- 이미 기본값과 같으면 보낼 것이 없다
  T.same(hum.default_commands(d, { LightMode = "Off", Mute = "On" }), {})
  d = hum.defaults_from_prefs { defaultMute = "off", defaultBrightness = "3", defaultLightMode = "Fix", defaultColor = "Candle" }
  T.same(hum.default_commands(d), { { Mute = "Off" }, { LightMode = "Fix" }, { LightColor = "Candle" }, { Brightness = 3 } })
  T.same(hum.default_commands(d, { Mute = "Off", LightMode = "Fix", LightColor = "Candle", Brightness = 3 }), {})
  d = hum.defaults_from_prefs { defaultBrightness = "1", defaultLightMode = "Cycle" }
  T.same(hum.default_commands(d), { { Mute = "On" }, { LightMode = "Cycle" }, { Brightness = 1 } })
  T.same(hum.default_commands(hum.defaults_from_prefs { defaultsEnabled = false }), {})
  -- 설정이 비어 있으면(처음 설치 직후) 프로파일 기본값과 같게
  T.same(hum.default_commands(hum.defaults_from_prefs(nil)), { { LightMode = "Off" }, { Mute = "On" } })
end)

T.case("조명 켜기: 기본 색으로 켠다", function()
  T.same(hum.commands_for_light_switch(false), { { LightMode = "Off" } })
  T.same(hum.commands_for_light_switch(true), { { LightMode = "Fix" } })
  local d = hum.defaults_from_prefs(nil)
  T.same(hum.commands_for_light_switch(true, d), { { LightMode = "Fix" }, { LightColor = "Blue" } })
  d = hum.defaults_from_prefs { defaultLightMode = "Cycle" }
  T.same(hum.commands_for_light_switch(true, d), { { LightMode = "Cycle" } })
end)

T.case("any_on / is_supported", function()
  T.eq(hum.any_on({ a = { Power = "Off" }, b = { Power = "On" } }), true)
  T.eq(hum.any_on({ a = { Power = "Off" } }), false)
  T.eq(hum.any_on({ a = {} }), true, "전원을 모르면 켜진 것으로")
  T.eq(hum.is_supported("NR07"), true); T.eq(hum.is_supported("NR08"), true)
  T.eq(hum.is_supported("MF03"), false)
end)

---------------------------------------------------------------- miro_api
local function fake_server(handler)
  local calls = {}
  local transport = function(payload)
    local req = json.decode(payload)
    calls[#calls + 1] = req
    local status, resp = handler(req, #calls)
    return status, resp and json.encode(resp) or ""
  end
  return transport, calls
end

T.case("envelope: 빈 body 는 {} 로, 인증 토큰 포함", function()
  local c = miro_api.new { transport = function() end, config = CONFIG, token = "T", uuid = function() return "U" end }
  local s = json.encode(c:envelope("account", "device_list", nil, true))
  T.ok(s:find('"body":{}', 1, true), "body 가 {} 여야 함: " .. s)
  T.ok(s:find('"authorization":"T"', 1, true))
  T.ok(s:find('"device_id":"ENC=="', 1, true))
  T.ok(s:find('"appVer":"9.9.9"', 1, true))
end)

T.case("로그인 후 기기 목록", function()
  local transport, calls = fake_server(function(req)
    if req.sub_type == "login" then
      T.eq(req.body.id, "me"); T.eq(req.body.pass, "pw"); T.eq(req.body.auth_param, CONFIG.client_id)
      T.eq(req.authorization, nil, "로그인에는 토큰을 싣지 않음")
      return 200, { body = { result = true, access_token = "tok1" } }
    end
    T.eq(req.authorization, "tok1")
    return 200, { body = { result = true, devices = { S1 = { model = "NR07" } } } }
  end)
  local c = miro_api.new { transport = transport, config = CONFIG, username = "me", password = "pw" }
  local devices = c:get_devices()
  T.eq(devices.S1.model, "NR07"); T.eq(#calls, 2); T.eq(c.token, "tok1")
end)

T.case("토큰 만료(-120) → 갱신 후 재시도", function()
  local transport, calls = fake_server(function(req, n)
    if req.sub_type == "query" and n == 1 then
      return 200, { body = { result = false }, error = { code = "-120", message = "expired" } }
    end
    if req.sub_type == "update_access_token" then
      return 200, { body = { result = true, access_token = "tok2" } }
    end
    T.eq(req.authorization, "tok2")
    T.eq(req.body.sync, true); T.eq(req.body.timeout, 3000)
    return 200, { body = { result = true, devices = { S1 = { Power = "On" } } } }
  end)
  local c = miro_api.new { transport = transport, config = CONFIG, username = "me", password = "pw", token = "old" }
  local states = c:query({ "S1" }, true)
  T.eq(states.S1.Power, "On"); T.eq(#calls, 3); T.eq(c.token, "tok2")
end)

T.case("AEB 가 200 아닌 코드(본문 없음) → 재로그인 후 재시도", function()
  local transport, calls = fake_server(function(req, n)
    if req.sub_type == "execute" and n == 1 then return 502, nil end
    if req.sub_type == "update_access_token" then return 500, nil end
    if req.sub_type == "login" then return 200, { body = { result = true, access_token = "tok3" } } end
    T.same(req.body.devices, { S1 = { { Power = "Off" } } })
    return 200, { body = { result = true } }
  end)
  local c = miro_api.new { transport = transport, config = CONFIG, username = "me", password = "pw", token = "old" }
  local r, e = c:execute("S1", { Power = "Off" })
  T.ok(r, e and e.message); T.eq(#calls, 4); T.eq(c.token, "tok3")
end)

T.case("AEB 가 400 과 미로 오류 본문을 함께 전달 → api 오류로 구분", function()
  local transport = fake_server(function()
    return 400, { body = { result = false }, error = { code = -111, message = "Request param missing or invalid" } }
  end)
  local c = miro_api.new { transport = transport, config = CONFIG, username = "me", password = "pw", token = "t" }
  local r, e = c:query({ "S1" }, false)
  T.eq(r, nil); T.eq(e.kind, "api"); T.eq(e.code, -111)
end)

T.case("400 + 토큰 만료 본문 → 갱신 후 재시도", function()
  local transport, calls = fake_server(function(req, n)
    if n == 1 then return 400, { body = { result = false }, error = { code = -121, message = "expired" } } end
    if req.sub_type == "update_access_token" then return 200, { body = { result = true, access_token = "tok9" } } end
    return 200, { body = { result = true, devices = {} } }
  end)
  local c = miro_api.new { transport = transport, config = CONFIG, username = "me", password = "pw", token = "old" }
  local r = c:get_devices()
  T.ok(r); T.eq(#calls, 3); T.eq(c.token, "tok9")
end)

T.case("로그인 중 연결 실패는 auth 가 아니라 network 로", function()
  local c = miro_api.new { transport = function() return nil, nil, "refused" end,
    config = CONFIG, username = "me", password = "pw" }
  local _, e = c:login()
  T.eq(e.kind, "network")
end)

T.case("네트워크 실패는 재시도하지 않고 그대로 돌려줌", function()
  local n = 0
  local c = miro_api.new { transport = function() n = n + 1; return nil, nil, "connection refused" end,
    config = CONFIG, username = "me", password = "pw", token = "t" }
  local r, e = c:query({ "S1" }, false)
  T.eq(r, nil); T.eq(e.kind, "network"); T.eq(n, 1)
end)

T.case("계정 미설정이면 로그인하지 않음", function()
  local n = 0
  local c = miro_api.new { transport = function() n = n + 1 end, config = CONFIG }
  local r, e = c:get_devices()
  T.eq(r, nil); T.eq(e.kind, "auth"); T.eq(n, 0)
end)
