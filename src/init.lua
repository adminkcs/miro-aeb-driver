--- 미로 가습기 엣지 드라이버 (AEB 경유 클라우드 연동).
--
-- 구조: 허브(이 드라이버) → AEB(EdgeBridge, LAN) → 미로 클라우드 → 가습기
--   - "미로 계정" 기기(부모, LAN): 설정에 AEB 주소·미로 계정을 넣는다.
--   - 가습기 기기(자식, EDGE_CHILD): 미로 serial 하나당 하나.
-- 설계: docs/DESIGN.md

local capabilities = require "st.capabilities"
local Driver = require "st.driver"
local log = require "log"
local cosock = require "cosock"
local http = cosock.asyncify "socket.http"
local ltn12 = require "ltn12"

local miro_api = require "miro_api"
local hum = require "humidifier"

local ok_cfg, local_config = pcall(require, "local_config")
if not ok_cfg then local_config = nil end

http.TIMEOUT = 12

local ACCOUNT_DNI = "miro-aeb-account"
local ACCOUNT_PROFILE = "miro-account"
local HUMIDIFIER_PROFILE = "miro-humidifier"

-- 폴링 관련 (miro_ha 실측값을 따른다)
local DEFAULT_INTERVAL = 10      -- 켜진 기기가 있을 때 기본 주기(초)
local IDLE_INTERVAL = 20         -- 다 꺼져 있을 때 최소 주기(초)
local SYNC_INTERVAL = 60         -- 기기를 깨워(sync) 조회하는 간격(초)
local SYNC_TIMEOUT_MS = 3000     -- sync 조회 때 서버가 기기를 기다리는 시간
local CONFIRM_DELAY = 1.5        -- 제어 후 확인 조회까지 기다리는 시간(초)
local OPTIMISTIC_HOLD = 3        -- 낙관적으로 넣은 값을 우선하는 시간(초)
local MAX_FAILURES = 3           -- 연속 실패가 이만큼이면 offline
local RETRY_SETUP_DELAY = 60     -- 설정 실패 후 다시 시도하는 간격(초)
local DEFAULTS_DELAY = 2         -- 켜진 뒤 기본값을 보내기까지 기다리는 시간(초)

-- 설정 기본값(= 아직 입력하지 않음)
local PLACEHOLDER = {
  bridgeAddr = "192.168.0.n:8088",
  miroId = "none",
  miroPassword = "none",
}

local function now()
  local ok, socket = pcall(require, "cosock.socket")
  if ok and socket and socket.gettime then return socket.gettime() end
  return os.time()
end

local mlog = {
  debug = function(msg) log.debug("[miro] " .. msg) end,
  info = function(msg) log.info("[miro] " .. msg) end,
  warn = function(msg) log.warn("[miro] " .. msg) end,
}

-- 계정 기기 id -> 실행 중 상태
local accounts = {}

-----------------------------------------------------------------------------
-- 기기 구분·조회
-----------------------------------------------------------------------------

local function is_child(device)
  return device.parent_assigned_child_key ~= nil
end

local function find_child(driver, account, serial)
  for _, d in ipairs(driver:get_devices()) do
    if d.parent_device_id == account.id and d.parent_assigned_child_key == serial then
      return d
    end
  end
  return nil
end

local function children_of(driver, account)
  local list = {}
  for _, d in ipairs(driver:get_devices()) do
    if d.parent_device_id == account.id and d.parent_assigned_child_key then
      list[#list + 1] = d
    end
  end
  return list
end

local function pref(device, name)
  local v = device.preferences and device.preferences[name]
  if v == nil or v == "" or v == PLACEHOLDER[name] then return nil end
  return v
end

-----------------------------------------------------------------------------
-- AEB 전달
-----------------------------------------------------------------------------

--- EdgeBridge 프로토콜: POST http://<AEB>/api/forward?url=<대상>
local function make_transport(bridge_addr, api_url)
  local url = "http://" .. bridge_addr .. "/api/forward?url=" .. api_url
  return function(payload)
    local chunks = {}
    local ok, code = http.request {
      url = url,
      method = "POST",
      headers = {
        ["Content-Type"] = "application/json",
        ["Content-Length"] = tostring(#payload),
        ["Accept"] = "application/json",
      },
      source = ltn12.source.string(payload),
      sink = ltn12.sink.table(chunks),
    }
    if not ok then return nil, nil, code end
    return code, table.concat(chunks)
  end
end

-----------------------------------------------------------------------------
-- 이벤트 발행 (값이 바뀐 것만)
-----------------------------------------------------------------------------

--- 조명 컴포넌트(NR08 프로파일에만 있음). 없으면 nil.
local function light_component(child)
  local comps = child.profile and child.profile.components
  return comps and comps.light or nil
end

--- 소리·조명·기본값을 다루는 기기인가 (NR08 프로파일 = 조명 컴포넌트가 있음)
local function has_light(child)
  return light_component(child) ~= nil or hum.spec(child.model).light == true
end

local function emit_supported_modes(child)
  local hidden = { visibility = { displayed = false } }
  local labels = hum.timer_labels()
  child:emit_event(capabilities.mode.supportedModes(labels, hidden))
  child:emit_event(capabilities.mode.supportedArguments(labels, hidden))
  local light = light_component(child)
  if light then
    local lights = hum.light_mode_labels()
    child:emit_component_event(light, capabilities.mode.supportedModes(lights, hidden))
    child:emit_component_event(light, capabilities.mode.supportedArguments(lights, hidden))
  end
end

local function emit_values(acct, child, state)
  local serial = child.parent_assigned_child_key
  local values = hum.to_values(state)
  local last = acct.last[serial] or {}
  acct.last[serial] = last

  local function changed(key, value)
    if value == nil or last[key] == value then return false end
    last[key] = value
    return true
  end

  if values.online then
    if last.online ~= true then child:online(); last.online = true end
  else
    if last.online ~= false then child:offline(); last.online = false end
    return
  end

  if changed("switch", values.switch) then
    child:emit_event(capabilities.switch.switch(values.switch))
  end
  if changed("humidifierMode", values.humidifierMode) then
    child:emit_event(capabilities.humidifierMode.humidifierMode(values.humidifierMode))
  end
  if changed("timer", values.timer) then
    child:emit_event(capabilities.mode.mode(values.timer))
  end
  if changed("humidity", values.humidity) then
    child:emit_event(capabilities.relativeHumidityMeasurement.humidity(values.humidity))
  end
  if changed("temperature", values.temperature) then
    child:emit_event(capabilities.temperatureMeasurement.temperature({ value = values.temperature, unit = "C" }))
  end
  if changed("battery", values.battery) then
    child:emit_event(capabilities.battery.battery(values.battery))
  end
  if changed("water", values.water) then
    child:emit_event(capabilities.waterSensor.water(values.water))
  end

  if has_light(child) then
    local lv = hum.light_values(state)
    if changed("mute", lv.mute) then
      child:emit_event(capabilities.audioMute.mute(lv.mute))
    end
    local light = light_component(child)
    if light then
      if changed("light_switch", lv.light_switch) then
        child:emit_component_event(light, capabilities.switch.switch(lv.light_switch))
      end
      if changed("light_level", lv.light_level) then
        child:emit_component_event(light, capabilities.switchLevel.level(lv.light_level))
      end
      if changed("light_mode", lv.light_mode) then
        child:emit_component_event(light, capabilities.mode.mode(lv.light_mode))
      end
    end
  end
end

local function mark_children_offline(driver, account, acct)
  for _, child in ipairs(children_of(driver, account)) do
    local last = acct.last[child.parent_assigned_child_key] or {}
    acct.last[child.parent_assigned_child_key] = last
    if last.online ~= false then child:offline(); last.online = false end
  end
end

-----------------------------------------------------------------------------
-- 폴링
-----------------------------------------------------------------------------

local poll -- 앞선 선언
local schedule_defaults -- 앞선 선언 (제어 절에서 정의)

local function persist_token(account, acct)
  local token = acct.client and acct.client.token
  if token and token ~= account:get_field("token") then
    account:set_field("token", token, { persist = true })
  end
end

local function schedule_poll(driver, account, delay)
  local acct = accounts[account.id]
  if not acct then return end
  if acct.timer then
    account.thread:cancel_timer(acct.timer)
    acct.timer = nil
  end
  acct.timer = account.thread:call_with_delay(delay, function()
    acct.timer = nil
    poll(driver, account)
  end)
end

local function merge_optimistic(acct, states)
  local t = now()
  for serial, entry in pairs(acct.optimistic) do
    if t >= entry.expiry then
      acct.optimistic[serial] = nil
    elseif states[serial] then
      for k, v in pairs(entry.values) do states[serial][k] = v end
    end
  end
end

poll = function(driver, account)
  local acct = accounts[account.id]
  if not acct or not acct.client then return end
  if acct.polling then return end
  acct.polling = true

  local serials = {}
  for serial in pairs(acct.devices) do serials[#serials + 1] = serial end

  local next_delay = acct.interval
  if #serials > 0 then
    local states, e
    local want_sync = (now() - acct.last_sync) >= SYNC_INTERVAL
    if want_sync then
      states, e = acct.client:query(serials, true, SYNC_TIMEOUT_MS)
      if states then
        acct.last_sync = now()
      elseif e.kind ~= "auth" then
        -- sync 는 기기 응답을 기다리므로 실패할 수 있다. 캐시라도 읽는다.
        mlog.debug("sync 조회 실패, 캐시 조회로 대체: " .. tostring(e.message))
        states, e = acct.client:query(serials, false)
      end
    else
      states, e = acct.client:query(serials, false)
    end

    if states then
      acct.failures = 0
      persist_token(account, acct)
      merge_optimistic(acct, states)
      for serial, state in pairs(states) do
        local prev = acct.states[serial]
        acct.states[serial] = state
        local child = find_child(driver, account, serial)
        if child then
          emit_values(acct, child, state)
          -- 꺼져 있던 기기가 켜졌다(리모컨·본체·미로 앱 등). 기본값을 맞춘다.
          -- 처음 조회(prev 없음)에서는 켜짐 여부를 알 수 없으므로 적용하지 않는다.
          if prev and prev.Power == "Off" and state.Power == "On" then
            schedule_defaults(driver, child)
          end
        end
      end
      if not hum.any_on(acct.states) then
        next_delay = math.max(acct.interval, IDLE_INTERVAL)
      end
    else
      acct.failures = acct.failures + 1
      mlog.warn(string.format("상태 조회 실패(%d회 연속): %s", acct.failures, tostring(e and e.message)))
      if acct.failures >= MAX_FAILURES then
        mark_children_offline(driver, account, acct)
      end
    end
  end

  acct.polling = false
  schedule_poll(driver, account, next_delay)
end

-----------------------------------------------------------------------------
-- 계정 설정·기기 목록
-----------------------------------------------------------------------------

local function stop_account(account)
  local acct = accounts[account.id]
  if acct and acct.timer then
    account.thread:cancel_timer(acct.timer)
  end
  accounts[account.id] = nil
end

local setup_account -- 앞선 선언

local function retry_setup_later(driver, account)
  account.thread:call_with_delay(RETRY_SETUP_DELAY, function()
    if accounts[account.id] == nil then setup_account(driver, account) end
  end)
end

local function load_devices(driver, account, acct)
  local devices, e = acct.client:get_devices()
  if not devices then return nil, e end
  persist_token(account, acct)

  acct.devices = {}
  for serial, info in pairs(devices) do
    local model = type(info) == "table" and info.model or nil
    if hum.is_supported(model) then
      acct.devices[serial] = info
      if not find_child(driver, account, serial) then
        local label = (type(info.nickname) == "string" and info.nickname ~= "")
          and info.nickname or ("미로 가습기 " .. tostring(model))
        mlog.info("가습기 기기 생성: " .. label .. " (" .. tostring(model) .. ")")
        driver:try_create_device {
          type = "EDGE_CHILD",
          parent_device_id = account.id,
          parent_assigned_child_key = serial,
          label = label,
          profile = hum.spec(model).profile or HUMIDIFIER_PROFILE,
          manufacturer = "MIRO",
          model = tostring(model),
          vendor_provided_label = "MIRO " .. tostring(model),
        }
      end
    else
      mlog.info("지원하지 않는 모델이라 건너뜀: " .. tostring(model))
    end
  end
  return true
end

setup_account = function(driver, account)
  stop_account(account)

  if not local_config then
    mlog.warn("src/local_config.lua 가 없어 동작할 수 없음 (tools/gen_local_config.py 로 생성 후 다시 패키징)")
    return
  end

  local bridge = pref(account, "bridgeAddr")
  local username = pref(account, "miroId")
  local password = pref(account, "miroPassword")
  if not bridge or not username or not password then
    mlog.info("설정 대기 중: 기기 설정에서 AEB 주소와 미로 계정을 입력하세요")
    return
  end
  if not bridge:match("^[%w%.%-]+:%d+$") then
    mlog.warn("AEB 주소 형식이 올바르지 않음 (예: 192.168.0.10:8088)")
    return
  end

  local interval = tonumber(account.preferences.pollInterval) or DEFAULT_INTERVAL
  if interval < 5 then interval = 5 end

  local acct = {
    client = miro_api.new {
      transport = make_transport(bridge, local_config.api_url),
      config = local_config,
      username = username,
      password = password,
      token = account:get_field("token"),
      log = mlog,
    },
    devices = {},
    states = {},
    last = {},
    optimistic = {},
    failures = 0,
    last_sync = 0,
    interval = interval,
    polling = false,
  }
  accounts[account.id] = acct

  local ok, e = load_devices(driver, account, acct)
  if not ok then
    mlog.warn("기기 목록 조회 실패: " .. tostring(e and e.message) .. " (" .. RETRY_SETUP_DELAY .. "초 뒤 다시 시도)")
    accounts[account.id] = nil
    retry_setup_later(driver, account)
    return
  end
  account:online()
  schedule_poll(driver, account, 1)
end

-----------------------------------------------------------------------------
-- 제어
-----------------------------------------------------------------------------

local function account_of(child)
  local parent = child:get_parent_device()
  if not parent then return nil end
  return parent, accounts[parent.id]
end

--- 명령 목록을 순서대로 하나씩 보낸다.
local function send_commands(driver, child, cmds)
  local account, acct = account_of(child)
  if not acct or not acct.client then
    mlog.warn("계정 연결이 준비되지 않아 명령을 보낼 수 없음")
    return
  end
  local serial = child.parent_assigned_child_key
  local state = acct.states[serial] or {}
  acct.states[serial] = state
  local was_on = (state.Power == "On")

  for _, cmd in ipairs(cmds) do
    local _, e = acct.client:execute(serial, cmd)
    if e then
      mlog.warn("제어 실패: " .. tostring(e.message))
      schedule_poll(driver, account, CONFIRM_DELAY)
      return
    end
    -- 화면을 먼저 바꾸고 잠시 그 값을 우선한다. 서버 캐시는 1초쯤 늦게 따라온다.
    hum.apply_command(state, cmd)
    local entry = acct.optimistic[serial] or { values = {} }
    for k, v in pairs(cmd) do entry.values[k] = v end
    if state.SteamLevel then entry.values.SteamLevel = state.SteamLevel end
    entry.expiry = now() + OPTIMISTIC_HOLD
    acct.optimistic[serial] = entry
  end
  persist_token(account, acct)
  emit_values(acct, child, state)

  -- 확인 조회는 기기를 깨워서 실제로 반영됐는지 본다.
  acct.last_sync = 0
  schedule_poll(driver, account, CONFIRM_DELAY)

  -- 스마트싱스에서 켰다. 폴링으로는 Off→On 을 볼 수 없으니(이미 On 으로 반영) 여기서 기본값을 맞춘다.
  if not was_on and state.Power == "On" then
    schedule_defaults(driver, child)
  end
end

--- 켜질 때 기본값(가습기 기기 설정)을 맞춘다. 켜진 직후 기기가 명령을 놓치지 않게 잠깐 기다린다.
schedule_defaults = function(driver, child)
  if not has_light(child) then return end
  local d = hum.defaults_from_prefs(child.preferences)
  if not d.enabled then return end
  child.thread:call_with_delay(DEFAULTS_DELAY, function()
    -- 기다리는 동안 바뀐 상태 기준으로, 이미 같은 값은 빼고 보낸다.
    local _, acct = account_of(child)
    local state = acct and acct.states[child.parent_assigned_child_key] or {}
    local cmds = hum.default_commands(d, state)
    if #cmds == 0 then return end
    mlog.info((child.label or "가습기") .. " 켜짐 → 기본값 적용 (" .. #cmds .. "개 명령)")
    send_commands(driver, child, cmds)
  end)
end

local function current_state(child)
  local _, acct = account_of(child)
  return acct and acct.states[child.parent_assigned_child_key] or {}
end

local function model_spec(child)
  local _, acct = account_of(child)
  local info = acct and acct.devices[child.parent_assigned_child_key]
  return hum.spec((info and info.model) or child.model)
end

local function is_light(command)
  return command and command.component == "light"
end

local function handle_switch_on(driver, device, command)
  if is_light(command) then
    local d = hum.defaults_from_prefs(device.preferences)
    send_commands(driver, device, hum.commands_for_light_switch(true, d.enabled and d or nil))
  else
    send_commands(driver, device, hum.commands_for_switch(true))
  end
end

local function handle_switch_off(driver, device, command)
  if is_light(command) then
    send_commands(driver, device, hum.commands_for_light_switch(false))
  else
    send_commands(driver, device, hum.commands_for_switch(false))
  end
end

local function handle_set_level(driver, device, command)
  send_commands(driver, device, hum.commands_for_light_level(command.args.level))
end

local function handle_mute(driver, device)
  send_commands(driver, device, hum.commands_for_mute(true))
end

local function handle_unmute(driver, device)
  send_commands(driver, device, hum.commands_for_mute(false))
end

local function handle_set_mute(driver, device, command)
  send_commands(driver, device, hum.commands_for_mute(command.args.state == "muted"))
end

local function handle_set_humidifier_mode(driver, device, command)
  local cmds, e = hum.commands_for_mode(command.args.humidifierMode, current_state(device), model_spec(device))
  if not cmds then
    mlog.warn(e)
    -- 화면이 고른 값에 머물지 않도록 현재 값을 다시 낸다.
    local _, acct = account_of(device)
    if acct then acct.last[device.parent_assigned_child_key] = nil end
    local state = current_state(device)
    if acct then emit_values(acct, device, state) end
    return
  end
  send_commands(driver, device, cmds)
end

local function handle_set_mode(driver, device, command)
  local cmds, e
  if is_light(command) then
    cmds, e = hum.commands_for_light_mode(command.args.mode)
  else
    cmds, e = hum.commands_for_timer(command.args.mode)
  end
  if not cmds then mlog.warn(e); return end
  send_commands(driver, device, cmds)
end

local function handle_refresh(driver, device)
  if is_child(device) then
    local account, acct = account_of(device)
    if acct then
      acct.last_sync = 0
      schedule_poll(driver, account, 0.1)
    end
  else
    -- 계정 기기: 기기 목록부터 다시 읽는다(새로 등록한 가습기 반영).
    setup_account(driver, device)
  end
end

-----------------------------------------------------------------------------
-- 수명 주기
-----------------------------------------------------------------------------

local function discovery(driver, _opts, _should_continue)
  for _, d in ipairs(driver:get_devices()) do
    if d.device_network_id == ACCOUNT_DNI then return end
  end
  mlog.info("미로 계정 기기 생성")
  driver:try_create_device {
    type = "LAN",
    device_network_id = ACCOUNT_DNI,
    label = "미로 계정 (AEB)",
    profile = ACCOUNT_PROFILE,
    manufacturer = "MIRO",
    model = "miroT-account",
    vendor_provided_label = "MIRO SmartHome Account",
  }
end

local function device_init(driver, device)
  if is_child(device) then
    emit_supported_modes(device)
    local account, acct = account_of(device)
    if acct then acct.last[device.parent_assigned_child_key] = nil end
    if account and acct then schedule_poll(driver, account, 1) end
    return
  end
  setup_account(driver, device)
end

local function device_added(driver, device)
  if is_child(device) then
    emit_supported_modes(device)
  end
end

local function device_info_changed(driver, device, _event, args)
  if is_child(device) then return end
  local old = (args and args.old_st_store and args.old_st_store.preferences) or {}
  local new = device.preferences or {}
  for _, key in ipairs({ "bridgeAddr", "miroId", "miroPassword", "pollInterval" }) do
    if old[key] ~= new[key] then
      if key == "miroId" or key == "miroPassword" then
        -- 계정이 바뀌면 저장해 둔 토큰은 버린다.
        device:set_field("token", nil, { persist = true })
      end
      mlog.info("설정 변경 감지, 다시 연결")
      setup_account(driver, device)
      return
    end
  end
end

local function device_removed(_driver, device)
  if not is_child(device) then stop_account(device) end
end

local miro_driver = Driver("miro-aeb-humidifier", {
  discovery = discovery,
  lifecycle_handlers = {
    init = device_init,
    added = device_added,
    infoChanged = device_info_changed,
    removed = device_removed,
  },
  capability_handlers = {
    [capabilities.switch.ID] = {
      [capabilities.switch.commands.on.NAME] = handle_switch_on,
      [capabilities.switch.commands.off.NAME] = handle_switch_off,
    },
    [capabilities.humidifierMode.ID] = {
      [capabilities.humidifierMode.commands.setHumidifierMode.NAME] = handle_set_humidifier_mode,
    },
    [capabilities.mode.ID] = {
      [capabilities.mode.commands.setMode.NAME] = handle_set_mode,
    },
    [capabilities.switchLevel.ID] = {
      [capabilities.switchLevel.commands.setLevel.NAME] = handle_set_level,
    },
    [capabilities.audioMute.ID] = {
      [capabilities.audioMute.commands.mute.NAME] = handle_mute,
      [capabilities.audioMute.commands.unmute.NAME] = handle_unmute,
      [capabilities.audioMute.commands.setMute.NAME] = handle_set_mute,
    },
    [capabilities.refresh.ID] = {
      [capabilities.refresh.commands.refresh.NAME] = handle_refresh,
    },
  },
})

mlog.info("드라이버 시작")
miro_driver:run()
