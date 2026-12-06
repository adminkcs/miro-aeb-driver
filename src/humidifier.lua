--- 미로 가습기 상태 ↔ 스마트싱스 capability 값 매핑 (순수 함수).
--
-- 값 체계는 miro_ha 의 models.json(NR07) 과 실기기 검증 기록을 따른다.
--   Power: On/Off, OperationMode: Manual/Auto, SteamLevel: Off/Low/Mid/High,
--   Timer: 0/1/4/8
-- 허브 라이브러리를 쓰지 않으므로 PC 에서 시험할 수 있다.

local M = {}

-- 지원 모델과 모델별 차이
--   auto:    OperationMode(Manual/Auto) 가 있는가
--   profile: 스마트싱스 기기 프로파일
--   light:   소리(Mute)·조명(LightMode/LightColor/Brightness)과 켜질 때 기본값을 다루는가
-- NR08 은 2026-12-06 실기기 feature 로 확인: OperationMode 없음, 미로컨 없음
-- (습도·온도·배터리 보고 없음). Mute·Brightness 는 곰습이로 제어 확인.
-- 조명 색·모드 값은 미로 앱 UI 메타데이터(0.1.28)의 NR08 자동화 정의에서 가져왔다.
M.MODELS = {
  NR07 = { auto = true, profile = "miro-humidifier" },
  NR08 = { auto = false, light = true, profile = "miro-humidifier-nr08" },
}

function M.is_supported(model)
  return model ~= nil and M.MODELS[tostring(model)] ~= nil
end

function M.spec(model)
  return M.MODELS[tostring(model)] or { auto = true, profile = "miro-humidifier" }
end

-- 오프라인 기기는 숫자 자리에 이 문자열을 보낸다.
M.UNAVAILABLE = "--"

-- humidifierMode(low/medium/high) ↔ SteamLevel
local STEAM_FOR_MODE = { low = "Low", medium = "Mid", high = "High" }
local MODE_FOR_STEAM = { Low = "low", Mid = "medium", High = "high" }

-- mode capability 로 보이는 타이머 선택지 (순서 유지)
M.TIMERS = {
  { label = "타이머 끔", value = 0 },
  { label = "1시간", value = 1 },
  { label = "4시간", value = 4 },
  { label = "8시간", value = 8 },
}

function M.timer_labels()
  local labels = {}
  for i, t in ipairs(M.TIMERS) do labels[i] = t.label end
  return labels
end

function M.timer_value(label)
  for _, t in ipairs(M.TIMERS) do
    if t.label == label then return t.value end
  end
  return nil
end

function M.timer_label(value)
  local n = tonumber(value)
  if n == nil then return nil end
  for _, t in ipairs(M.TIMERS) do
    if t.value == n then return t.label end
  end
  return nil
end

function M.to_number(value)
  if value == nil or value == M.UNAVAILABLE then return nil end
  return tonumber(value)
end

function M.to_bool(value)
  if type(value) == "boolean" then return value end
  if type(value) == "string" then
    if value == "On" or value == "true" or value == "True" then return true end
    if value == "Off" or value == "false" or value == "False" then return false end
  end
  if type(value) == "number" then return value ~= 0 end
  return nil
end

local function clamp_int(n, lo, hi)
  if n == nil then return nil end
  n = math.floor(n + 0.5)
  if n < lo then n = lo end
  if n > hi then n = hi end
  return n
end

--- 현재 상태의 humidifierMode 값. 알 수 없으면 nil.
function M.humidifier_mode(state)
  if state.OperationMode == "Auto" then return "auto" end
  return MODE_FOR_STEAM[state.SteamLevel]
end

-----------------------------------------------------------------------------
-- 조명·소리 (NR08)
-----------------------------------------------------------------------------

-- 조명 색 (미로 앱 표기 순서). label 은 스마트싱스 화면에 보일 이름.
M.LIGHT_COLORS = {
  { value = "IceWhite", label = "아이스화이트" },
  { value = "YellowWhite", label = "옐로우화이트" },
  { value = "Lime", label = "라임" },
  { value = "LightGreen", label = "라이트그린" },
  { value = "DawnBlue", label = "던블루" },
  { value = "EmeraldGreen", label = "에메랄드그린" },
  { value = "Blue", label = "블루" },
  { value = "LilacMagenta", label = "라일락마젠타" },
  { value = "CherryBlossom", label = "체리블라섬" },
  { value = "PinkWhite", label = "핑크화이트" },
  { value = "GrapeFruit", label = "그레이프루트" },
  { value = "Candle", label = "캔들" },
}
-- 조명 mode 선택지 맨 앞: 색이 계속 바뀌는 순환 모드
M.CYCLE_LABEL = "순환 모드"

function M.light_mode_labels()
  local labels = { M.CYCLE_LABEL }
  for _, c in ipairs(M.LIGHT_COLORS) do labels[#labels + 1] = c.label end
  return labels
end

local function color_by(field, v)
  for _, c in ipairs(M.LIGHT_COLORS) do
    if c[field] == v then return c end
  end
  return nil
end

function M.is_light_color(value) return color_by("value", value) ~= nil end

--- 밝기 1~5단 ↔ switchLevel 20~100%
function M.level_for_brightness(b)
  b = tonumber(b)
  if not b or b < 1 then return nil end
  if b > 5 then b = 5 end
  return math.floor(b) * 20
end

function M.brightness_for_level(level)
  level = tonumber(level) or 0
  if level <= 0 then return 0 end
  local b = math.floor((level + 10) / 20)
  if b < 1 then b = 1 end
  if b > 5 then b = 5 end
  return b
end

--- 조명·소리 상태 → { mute, light_switch, light_level, light_mode }
function M.light_values(state)
  state = state or {}
  local v = {}
  if state.Mute == "On" then v.mute = "muted"
  elseif state.Mute == "Off" then v.mute = "unmuted" end
  if state.LightMode == "Off" then v.light_switch = "off"
  elseif state.LightMode == "Fix" or state.LightMode == "Cycle" then v.light_switch = "on" end
  v.light_level = M.level_for_brightness(state.Brightness)
  if state.LightMode == "Cycle" then
    v.light_mode = M.CYCLE_LABEL
  else
    local c = color_by("value", state.LightColor)
    if c then v.light_mode = c.label end
  end
  return v
end

--- 음소거 명령. muted=true 면 소리를 끈다.
function M.commands_for_mute(muted)
  return { { Mute = muted and "On" or "Off" } }
end

--- 조명 켜기/끄기.
-- d(기본값 묶음)가 있으면 켤 때 기본 모드·색으로 켠다(순환이면 색 없이).
-- 꺼진 조명에 색 명령을 먼저 보내면 그 색으로 잠깐 켜지므로, 색은 켤 때만 보낸다.
function M.commands_for_light_switch(on, d)
  if not on then return { { LightMode = "Off" } } end
  if d and d.lightMode == "Cycle" then return { { LightMode = "Cycle" } } end
  local cmds = { { LightMode = "Fix" } }
  if d and M.is_light_color(d.color) then cmds[2] = { LightColor = d.color } end
  return cmds
end

--- 밝기(%) 설정. 0 이면 조명 끄기(미로 앱 슬라이더 0칸과 같음).
function M.commands_for_light_level(level)
  local b = M.brightness_for_level(level)
  if b == 0 then return { { LightMode = "Off" } } end
  return { { Brightness = b } }
end

--- 조명 색/순환 선택.
function M.commands_for_light_mode(label)
  if label == M.CYCLE_LABEL then return { { LightMode = "Cycle" } } end
  local c = color_by("label", label)
  if not c then return nil, "지원하지 않는 조명 선택: " .. tostring(label) end
  return { { LightMode = "Fix" }, { LightColor = c.value } }
end

--- 기기 설정(preferences) → 기본값 묶음.
-- 설정 이름은 profiles/miro-humidifier-nr08.yml 과 같아야 한다.
function M.defaults_from_prefs(p)
  p = p or {}
  return {
    enabled = p.defaultsEnabled ~= false,
    mute = (p.defaultMute or "on") == "on",
    brightness = tonumber(p.defaultBrightness or "0") or 0,
    lightMode = p.defaultLightMode or "Fix",
    color = p.defaultColor or "Blue",
  }
end

--- 켜질 때 맞출 기본값 명령 (순서대로 하나씩 보낸다).
-- d: { enabled, mute(bool), brightness(0~5), lightMode("Fix"/"Cycle"), color(값) }
-- state: 현재 기기 상태. 이미 같은 값인 명령은 빼서 조명이 깜빡이지 않게 한다.
-- 밝기 0 = 조명 끔. 끄는 데는 색 명령을 보내지 않는다(실기기: 색 명령이 그 색으로 켜서
-- 블루로 잠깐 켜졌다 꺼졌음, 2026-12-06 곰습이). 기본 색은 조명을 켤 때 적용한다.
function M.default_commands(d, state)
  d = d or {}
  state = state or {}
  if d.enabled == false then return {} end
  local cmds = {}
  local function add(k, v)
    if state[k] ~= v then cmds[#cmds + 1] = { [k] = v } end
  end
  -- 조명을 먼저 끄고 나서 소리를 맞춘다(보이는 변화가 가장 짧게).
  local b = tonumber(d.brightness)
  if b ~= nil and b <= 0 then add("LightMode", "Off") end
  if d.mute ~= nil then add("Mute", d.mute and "On" or "Off") end
  if b == nil or b <= 0 then return cmds end
  local cycle = d.lightMode == "Cycle"
  add("LightMode", cycle and "Cycle" or "Fix")
  if not cycle and M.is_light_color(d.color) then add("LightColor", d.color) end
  local level = math.min(5, math.floor(b))
  if tonumber(state.Brightness) ~= level then cmds[#cmds + 1] = { Brightness = level } end
  return cmds
end

--- 미로 상태 → capability 값 묶음. 값을 모르는 항목은 nil 로 둔다.
-- 반환: { online, switch, humidifierMode, timer, humidity, temperature, battery, water }
function M.to_values(state)
  state = state or {}
  local v = {}

  local conn = M.to_bool(state.Connectivity)
  v.online = (conn ~= false)

  if state.Power == "On" then v.switch = "on"
  elseif state.Power == "Off" then v.switch = "off" end

  v.humidifierMode = M.humidifier_mode(state)
  v.timer = M.timer_label(state.Timer)

  local humidity = M.to_number(state.Humidity)
  if humidity then v.humidity = clamp_int(humidity, 0, 100) end

  local temperature = M.to_number(state.Temperature)
  if temperature then v.temperature = temperature end

  local battery = M.to_number(state.BatteryGauge)
  if battery then v.battery = clamp_int(battery, 0, 100) end

  local empty = M.to_bool(state.EmptyWater)
  if empty ~= nil then v.water = empty and "dry" or "wet" end

  return v
end

--- humidifierMode 설정에 필요한 미로 명령 목록 (순서대로 하나씩 보낸다).
-- 꺼져 있으면 먼저 켠다. 세기를 고른다는 건 켜서 쓰겠다는 뜻으로 본다.
function M.commands_for_mode(mode, state, spec)
  state = state or {}
  spec = spec or { auto = true }
  local cmds = {}
  if mode == "auto" then
    if not spec.auto then return nil, "이 모델은 자동 모드가 없음" end
    if state.Power ~= "On" then cmds[#cmds + 1] = { Power = "On" } end
    cmds[#cmds + 1] = { OperationMode = "Auto" }
    return cmds
  end

  local steam = STEAM_FOR_MODE[mode]
  if not steam then return nil, "지원하지 않는 모드: " .. tostring(mode) end

  if state.Power ~= "On" then cmds[#cmds + 1] = { Power = "On" } end
  -- 자동 모드에서는 세기를 직접 못 바꾸므로 수동으로 먼저 바꾼다(자동 모드가 있는 모델만).
  if spec.auto and state.OperationMode ~= "Manual" then
    cmds[#cmds + 1] = { OperationMode = "Manual" }
  end
  cmds[#cmds + 1] = { SteamLevel = steam }
  return cmds
end

--- 타이머 설정 명령.
function M.commands_for_timer(label)
  local value = M.timer_value(label)
  if value == nil then return nil, "지원하지 않는 타이머: " .. tostring(label) end
  return { { Timer = value } }
end

--- 전원 명령.
function M.commands_for_switch(on)
  return { { Power = on and "On" or "Off" } }
end

--- 명령이 함께 바꾸는 값까지 상태에 반영한다(낙관적 반영용).
-- 실기기 확인: 가습기는 전원을 켜면 분무 세기가 자동으로 Low 가 된다.
function M.apply_command(state, command)
  for k, val in pairs(command) do state[k] = val end
  if command.Power == "On" and command.SteamLevel == nil
      and (state.SteamLevel == nil or state.SteamLevel == "Off") then
    state.SteamLevel = "Low"
  end
  return state
end

--- 켜진 기기가 하나라도 있는가 (폴링 주기 결정용). 전원을 모르면 켜진 것으로 본다.
function M.any_on(states)
  local known = false
  for _, s in pairs(states or {}) do
    if s.Power == "On" then return true end
    if s.Power ~= nil then known = true end
  end
  return not known
end

return M
