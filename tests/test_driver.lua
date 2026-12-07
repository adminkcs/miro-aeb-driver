--- 드라이버 전체 흐름 시험 (SmartThings 허브 라이브러리를 흉내 낸 스텁 사용).
-- 스캔 → 설정 입력 → 로그인·기기 목록 → 가습기 생성 → 폴링 → 제어 → 장애.
-- 실제 허브 동작과 다를 수 있으므로 허브 설치 시험을 대신하지 못한다.

local T = require "tests.tiny"
local json = require "st.json"

----------------------------------------------------------------- 스텁: 시계·타이머
local clock = 1000
local timers = {}

local function run_timers()
  local due = timers
  timers = {}
  table.sort(due, function(a, b) return a.delay < b.delay end)
  for _, t in ipairs(due) do
    if not t.cancelled then clock = clock + t.delay; t.fn() end
  end
end

----------------------------------------------------------------- 스텁: capabilities
local events = {}
local function attribute(cap_id, name)
  return setmetatable({ NAME = name }, {
    __call = function(_, value, opts)
      return { capability = cap_id, attribute = name, value = value, opts = opts }
    end,
  })
end
local capabilities = setmetatable({}, {
  __index = function(t, cap_id)
    local cap = setmetatable({ ID = cap_id }, {
      __index = function(c, key)
        if key == "commands" then
          local cmds = setmetatable({}, { __index = function(_, n) return { NAME = n } end })
          rawset(c, "commands", cmds); return cmds
        end
        local a = attribute(cap_id, key); rawset(c, key, a); return a
      end,
    })
    rawset(t, cap_id, cap)
    return cap
  end,
})

----------------------------------------------------------------- 스텁: 기기·드라이버
local driver_obj
local next_id = 0

local function new_device(info)
  next_id = next_id + 1
  local d = {
    id = "dev-" .. next_id,
    device_network_id = info.device_network_id,
    parent_device_id = info.parent_device_id,
    parent_assigned_child_key = info.parent_assigned_child_key,
    label = info.label, profile_name = info.profile, model = info.model,
    profile = { id = info.profile, components = { main = { id = "main" } } },
    preferences = {}, fields = {}, online_state = nil,
  }
  if info.profile == "miro-humidifier-nr08" then
    d.profile.components.light = { id = "light" }
    -- 프로파일 기본값과 같게
    d.preferences = { defaultsEnabled = true, defaultMute = "on", defaultBrightness = "0",
                      defaultLightMode = "Fix", defaultColor = "Blue" }
  end
  if info.profile == "miro-account" then
    d.preferences = { bridgeAddr = "192.168.0.n:8088", miroId = "none", miroPassword = "none", pollInterval = 10 }
  end
  d.thread = {
    call_with_delay = function(_, delay, fn)
      local t = { delay = delay, fn = fn }; timers[#timers + 1] = t; return t
    end,
    cancel_timer = function(_, t) t.cancelled = true end,
  }
  function d:emit_event(ev) events[#events + 1] = { device = self, ev = ev, component = "main" } end
  function d:emit_component_event(comp, ev) events[#events + 1] = { device = self, ev = ev, component = comp.id } end
  function d:online() self.online_state = true end
  function d:offline() self.online_state = false end
  function d:get_field(k) return self.fields[k] end
  function d:set_field(k, v) self.fields[k] = v end
  function d:get_parent_device()
    for _, x in ipairs(driver_obj.devices) do if x.id == self.parent_device_id then return x end end
  end
  return d
end

local function Driver(name, template)
  driver_obj = { name = name, template = template, devices = {} }
  function driver_obj:get_devices() return self.devices end
  function driver_obj:try_create_device(info)
    local d = new_device(info)
    self.devices[#self.devices + 1] = d
    self.template.lifecycle_handlers.added(self, d)
    self.template.lifecycle_handlers.init(self, d)
  end
  function driver_obj:run() end
  return driver_obj
end

----------------------------------------------------------------- 스텁: 미로 서버 (AEB 너머)
local server = {
  devices = {
    S1 = { model = "NR07", nickname = "거실 가습기" },
    S2 = { model = "MF03", nickname = "선풍기" },
    S3 = { model = "NR08", nickname = "곰습이" },
  },
  states = {
    S3 = { Power = "On", SteamLevel = "Low", Timer = 0, Connectivity = true,
           Mute = "Off", LightMode = "Off", LightColor = "NotAssigned", Brightness = 5 },
    S1 = { Power = "On", OperationMode = "Manual", SteamLevel = "Mid", Timer = 0,
           Humidity = "45", Temperature = "22.5", BatteryGauge = "80", EmptyWater = "Off", Connectivity = true },
  },
  apply_execute = true,  -- false 면 제어가 캐시에 늦게 반영되는 상황을 흉내
  down = false,
  requests = {},
}

local EXPECTED_URL = "http://192.168.0.10:8088/api/forward?url=https://example.invalid/api"

local http_stub = {
  request = function(req)
    T.eq(req.url, EXPECTED_URL, "AEB 전달 URL")
    T.eq(req.method, "POST")
    if server.down then return nil, "connection refused" end
    local body = {}
    while true do local chunk = req.source(); if not chunk then break end; body[#body + 1] = chunk end
    local payload = table.concat(body)
    T.eq(req.headers["Content-Length"], tostring(#payload))
    local r = json.decode(payload)
    server.requests[#server.requests + 1] = r
    local resp
    if r.sub_type == "login" then
      resp = { body = { result = true, access_token = "tok-A" } }
    elseif r.sub_type == "device_list" then
      resp = { body = { result = true, devices = server.devices } }
    elseif r.sub_type == "query" then
      local out = {}
      for _, s in ipairs(r.body.devices) do
        local copy = {}
        for k, v in pairs(server.states[s] or {}) do copy[k] = v end
        out[s] = copy
      end
      resp = { body = { result = true, devices = out } }
    elseif r.sub_type == "execute" then
      for serial, cmds in pairs(r.body.devices) do
        for _, cmd in ipairs(cmds) do
          if server.apply_execute then
            for k, v in pairs(cmd) do server.states[serial][k] = v end
          end
        end
      end
      resp = { body = { result = true } }
    end
    req.sink(json.encode(resp))
    return 1, 200
  end,
}

package.preload["st.capabilities"] = function() return capabilities end
package.preload["st.driver"] = function() return Driver end
package.preload["log"] = function()
  return { debug = function() end, info = function() end, warn = function() end }
end
package.preload["cosock"] = function() return { asyncify = function() return http_stub end } end
package.preload["cosock.socket"] = function() return { gettime = function() return clock end } end
package.preload["ltn12"] = function()
  return {
    source = { string = function(s) local done = false
      return function() if done then return nil end; done = true; return s end end },
    sink = { table = function(t) return function(chunk) if chunk then t[#t + 1] = chunk end; return 1 end end },
  }
end
-- 실제 local_config.lua 대신 가짜 값을 쓴다(실제 값은 시험에서 읽지 않는다).
package.preload["local_config"] = function()
  return { api_url = "https://example.invalid/api", client_id = "cid0123456789abc",
           device_id = "ENC==", app_version = "9.9.9", ui_version = "1.2.3" }
end

dofile("src/init.lua")
local drv = driver_obj

----------------------------------------------------------------- 도우미
local function account() for _, d in ipairs(drv.devices) do if d.profile_name == "miro-account" then return d end end end
local function child(serial)
  for _, d in ipairs(drv.devices) do if d.parent_assigned_child_key == serial then return d end end
end
local function values_for(dev, attr, comp)
  local out = {}
  for _, e in ipairs(events) do
    if e.device == dev and e.ev.attribute == attr and e.component == (comp or "main") then out[#out + 1] = e.ev.value end
  end
  return out
end
local function last_value(dev, attr, comp) local v = values_for(dev, attr, comp); return v[#v] end
local function count_requests(sub) local n = 0
  for _, r in ipairs(server.requests) do if r.sub_type == sub then n = n + 1 end end; return n end

----------------------------------------------------------------- 시나리오
T.case("스캔하면 계정 기기 1개, 다시 스캔해도 늘지 않음", function()
  drv.template.discovery(drv, {}, function() return false end)
  drv.template.discovery(drv, {}, function() return false end)
  T.eq(#drv.devices, 1); T.eq(account().device_network_id, "miro-aeb-account")
  T.eq(#server.requests, 0, "설정 전에는 서버를 부르지 않음")
end)

T.case("설정 입력 → 로그인·목록 → NR07 만 가습기 기기 생성", function()
  local acc = account()
  local old = { preferences = {} }
  for k, v in pairs(acc.preferences) do old.preferences[k] = v end
  acc.preferences.bridgeAddr = "192.168.0.10:8088"
  acc.preferences.miroId = "me"
  acc.preferences.miroPassword = "pw"
  drv.template.lifecycle_handlers.infoChanged(drv, acc, "infoChanged", { old_st_store = old })

  T.eq(count_requests("login"), 1); T.eq(count_requests("device_list"), 1)
  T.ok(child("S1"), "S1 가습기 기기"); T.eq(child("S2"), nil, "MF03 은 만들지 않음")
  T.ok(child("S3"), "S3 NR08 가습기 기기")
  T.eq(child("S3").profile_name, "miro-humidifier-nr08", "NR08 은 미로컨 항목 없는 프로파일")
  T.eq(child("S1").label, "거실 가습기"); T.eq(child("S1").profile_name, "miro-humidifier")
  T.eq(acc.fields.token, "tok-A", "토큰 저장")
  T.same(last_value(child("S1"), "supportedModes"), { "타이머 끔", "1시간", "4시간", "8시간" })
end)

T.case("첫 폴링(sync) → capability 이벤트", function()
  run_timers()
  local q = server.requests[#server.requests]
  T.eq(q.sub_type, "query"); T.eq(q.body.sync, true, "처음엔 기기를 깨움")
  T.eq(q.authorization, "tok-A")
  local c = child("S1")
  T.eq(c.online_state, true)
  T.eq(last_value(c, "switch"), "on"); T.eq(last_value(c, "humidifierMode"), "medium")
  T.eq(last_value(c, "mode"), "타이머 끔"); T.eq(last_value(c, "humidity"), 45)
  T.same(last_value(c, "temperature"), { value = 22.5, unit = "C" })
  T.eq(last_value(c, "battery"), 80); T.eq(last_value(c, "water"), nil, "waterSensor 이벤트를 내지 않는다")
end)

T.case("값이 같으면 이벤트를 다시 내지 않음, 두 번째 폴링은 캐시 조회", function()
  local before = #events
  run_timers()
  T.eq(#events, before)
  T.eq(server.requests[#server.requests].body.sync, nil)
end)

T.case("세기 high 설정 → SteamLevel 명령, 캐시가 늦어도 화면 유지", function()
  server.apply_execute = false
  local c = child("S1")
  drv.template.capability_handlers.humidifierMode.setHumidifierMode(
    drv, c, { args = { humidifierMode = "high" } })
  local ex = server.requests[#server.requests]
  T.eq(ex.sub_type, "execute")
  T.same(ex.body.devices, { S1 = { { SteamLevel = "High" } } })
  T.eq(last_value(c, "humidifierMode"), "high")

  run_timers()  -- 1.5초 뒤 확인 조회(서버는 아직 Mid)
  local q = server.requests[#server.requests]
  T.eq(q.sub_type, "query"); T.eq(q.body.sync, true, "확인 조회는 기기를 깨움")
  T.eq(last_value(c, "humidifierMode"), "high", "낙관적 값 유지")
  server.apply_execute = true
end)

T.case("꺼진 상태에서 auto → 전원 켜기 후 Auto", function()
  server.states.S1.Power = "Off"
  clock = clock + 10
  run_timers()
  local c = child("S1")
  T.eq(last_value(c, "switch"), "off")
  local n = #server.requests
  drv.template.capability_handlers.humidifierMode.setHumidifierMode(
    drv, c, { args = { humidifierMode = "auto" } })
  T.same(server.requests[n + 1].body.devices, { S1 = { { Power = "On" } } })
  T.same(server.requests[n + 2].body.devices, { S1 = { { OperationMode = "Auto" } } })
  T.eq(last_value(c, "switch"), "on"); T.eq(last_value(c, "humidifierMode"), "auto")
end)

T.case("NR08: auto 는 보내지 않고 화면을 현재 값으로 되돌림, high 는 세기만", function()
  local c = child("S3")
  T.eq(last_value(c, "humidifierMode"), "low")
  local n = #server.requests
  drv.template.capability_handlers.humidifierMode.setHumidifierMode(
    drv, c, { args = { humidifierMode = "auto" } })
  T.eq(#server.requests, n, "서버에 명령을 보내지 않음")
  T.eq(last_value(c, "humidifierMode"), "low")
  drv.template.capability_handlers.humidifierMode.setHumidifierMode(
    drv, c, { args = { humidifierMode = "high" } })
  T.same(server.requests[#server.requests].body.devices, { S3 = { { SteamLevel = "High" } } })
  T.eq(last_value(c, "humidifierMode"), "high")
end)

local function cmds_since(n, serial)
  local out = {}
  for i = n + 1, #server.requests do
    local r = server.requests[i]
    if r.sub_type == "execute" and r.body.devices[serial] then
      out[#out + 1] = r.body.devices[serial][1]
    end
  end
  return out
end

T.case("NR08 소리·조명 상태 이벤트 (조명 컴포넌트)", function()
  local c = child("S3")
  T.eq(last_value(c, "mute"), "unmuted")
  T.eq(last_value(c, "switch", "light"), "off")
  T.eq(last_value(c, "level", "light"), 100)
  T.same(last_value(c, "supportedModes", "light")[1], "순환 모드")
  T.eq(last_value(c, "mode", "light"), nil, "색 NotAssigned 는 표시하지 않음")
  T.eq(last_value(c, "switch"), "on", "본체 전원은 main 컴포넌트")
end)

T.case("NR08 앱 조작: 색 블루, 밝기 40%, 밝기 0, 순환, 음소거", function()
  local c, h = child("S3"), drv.template.capability_handlers
  local n = #server.requests
  h.mode.setMode(drv, c, { component = "light", args = { mode = "블루" } })
  T.same(cmds_since(n, "S3"), { { LightMode = "Fix" }, { LightColor = "Blue" } })
  T.eq(last_value(c, "mode", "light"), "블루"); T.eq(last_value(c, "switch", "light"), "on")
  T.eq(last_value(c, "mode"), "타이머 끔", "타이머 mode 는 그대로")

  n = #server.requests
  h.switchLevel.setLevel(drv, c, { component = "light", args = { level = 40 } })
  T.same(cmds_since(n, "S3"), { { Brightness = 2 } })
  T.eq(last_value(c, "level", "light"), 40)

  n = #server.requests
  h.switchLevel.setLevel(drv, c, { component = "light", args = { level = 0 } })
  T.same(cmds_since(n, "S3"), { { LightMode = "Off" } })

  n = #server.requests
  h.mode.setMode(drv, c, { component = "light", args = { mode = "순환 모드" } })
  T.same(cmds_since(n, "S3"), { { LightMode = "Cycle" } })
  T.eq(last_value(c, "mode", "light"), "순환 모드")

  n = #server.requests
  h.audioMute.mute(drv, c, { component = "main", args = {} })
  T.same(cmds_since(n, "S3"), { { Mute = "On" } })
  T.eq(last_value(c, "mute"), "muted")
  h.audioMute.setMute(drv, c, { component = "main", args = { state = "unmuted" } })
  T.eq(last_value(c, "mute"), "unmuted")
end)

T.case("리모컨으로 켜짐(폴링에서 Off→On 감지) → 2초 뒤 기본값: 조명 끔·무음 (색 명령 없음)", function()
  local c = child("S3")
  server.states.S3.Power = "Off"
  clock = clock + 10; run_timers()
  T.eq(last_value(c, "switch"), "off")
  server.states.S3.Power = "On"      -- 리모컨으로 켬
  server.states.S3.LightMode = "Fix"
  local n = #server.requests
  clock = clock + 10; run_timers()   -- 폴링이 켜짐 감지 → 기본값 예약
  run_timers()                       -- 2초 뒤 기본값 전송
  T.same(cmds_since(n, "S3"), { { LightMode = "Off" }, { Mute = "On" } })
  T.eq(last_value(c, "mute"), "muted"); T.eq(last_value(c, "switch", "light"), "off")
  -- 조명이 꺼진 채로 껐다 켜면(기기가 꺼짐 상태를 기억) 보낼 것이 없다
  server.states.S3.Power = "Off"
  clock = clock + 10; run_timers()
  server.states.S3.Power = "On"
  n = #server.requests
  clock = clock + 10; run_timers(); run_timers()
  T.same(cmds_since(n, "S3"), {})
end)

T.case("스마트싱스에서 조명 켜면 기본 색(블루)으로", function()
  local c, h = child("S3"), drv.template.capability_handlers
  server.states.S3.LightColor = "Lime"
  local n = #server.requests
  h.switch.on(drv, c, { component = "light", args = {} })
  T.same(cmds_since(n, "S3"), { { LightMode = "Fix" }, { LightColor = "Blue" } })
  T.eq(last_value(c, "mode", "light"), "블루")
  h.switch.off(drv, c, { component = "light", args = {} })
end)

T.case("앱으로 켜면 기본값 적용, 가습기마다 다른 설정(밝기 2단)", function()
  local c, h = child("S3"), drv.template.capability_handlers
  h.switch.off(drv, c, { component = "main", args = {} })
  run_timers()
  c.preferences.defaultBrightness = "2"
  c.preferences.defaultMute = "off"
  local n = #server.requests
  h.switch.on(drv, c, { component = "main", args = {} })
  run_timers()
  -- 색(블루)·밝기(2단)는 앞선 시험에서 이미 같은 값이라 생략된다
  T.same(cmds_since(n, "S3"), { { Power = "On" }, { Mute = "Off" }, { LightMode = "Fix" } })
  T.eq(last_value(c, "level", "light"), 40)
end)

T.case("기본값 적용을 끄면 켜져도 보내지 않음, 조명 켜기/끄기는 본체 전원과 별개", function()
  local c, h = child("S3"), drv.template.capability_handlers
  h.switch.off(drv, c, { component = "main", args = {} })
  run_timers()
  c.preferences.defaultsEnabled = false
  local n = #server.requests
  h.switch.on(drv, c, { component = "main", args = {} })
  run_timers()
  T.same(cmds_since(n, "S3"), { { Power = "On" } })
  n = #server.requests
  h.switch.on(drv, c, { component = "light", args = {} })
  T.same(cmds_since(n, "S3"), { { LightMode = "Fix" } })
  c.preferences.defaultsEnabled = true
end)

T.case("NR07 은 기본값을 보내지 않음", function()
  local c, h = child("S1"), drv.template.capability_handlers
  h.switch.off(drv, c, { component = "main", args = {} })
  run_timers()
  local n = #server.requests
  h.switch.on(drv, c, { component = "main", args = {} })
  run_timers()
  T.same(cmds_since(n, "S1"), { { Power = "On" } })
end)

T.case("타이머·전원 끄기", function()
  local c = child("S1")
  drv.template.capability_handlers.mode.setMode(drv, c, { args = { mode = "4시간" } })
  T.same(server.requests[#server.requests].body.devices, { S1 = { { Timer = 4 } } })
  T.eq(last_value(c, "mode"), "4시간")
  drv.template.capability_handlers.switch.off(drv, c)
  T.same(server.requests[#server.requests].body.devices, { S1 = { { Power = "Off" } } })
  T.eq(last_value(c, "switch"), "off")
end)

T.case("전부 꺼지면 폴링 주기를 20초로", function()
  server.states.S3.Power = "Off"
  clock = clock + 10
  run_timers()
  T.eq(timers[#timers].delay, 20)
end)

T.case("AEB 가 3번 연속 응답 없으면 offline, 복구되면 online", function()
  server.down = true
  run_timers(); run_timers()
  T.eq(child("S1").online_state, true, "2번까지는 유지")
  run_timers()
  T.eq(child("S1").online_state, false)
  server.down = false
  run_timers()
  T.eq(child("S1").online_state, true)
end)

T.case("계정 기기 새로고침 → 목록 다시 읽기, 기기는 중복 생성 안 함", function()
  local n = #drv.devices
  drv.template.capability_handlers.refresh.refresh(drv, account(), {})
  T.eq(count_requests("device_list"), 2); T.eq(#drv.devices, n)
end)
