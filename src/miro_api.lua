--- 미로(miroT v2) 클라우드 API 클라이언트.
--
-- 엣지 드라이버는 인터넷에 직접 나갈 수 없으므로 실제 전송은 주입받은
-- transport 함수(AEB 전달)가 맡는다. 이 모듈은 허브 라이브러리에 의존하지
-- 않아 PC 에서 단위 시험을 돌릴 수 있다.
--
-- 참고: github.com/ripe-avocado/miro_ha custom_components/mirot/api.py

local ok_json, json = pcall(require, "st.json")
if not ok_json then json = require "dkjson" end

local M = {}

-- 토큰 만료를 뜻하는 서버 오류 코드
M.AUTH_ERROR_CODES = { [-120] = true, [-121] = true }

--- JSON 으로 보낼 때 빈 테이블이 [] 가 아니라 {} 가 되게 표시한다.
-- 서버는 body: null 이나 [] 를 거부한다.
function M.object(t)
  return setmetatable(t or {}, { __jsontype = "object" })
end

local function uuid4()
  local template = "xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx"
  return (template:gsub("[xy]", function(c)
    local v = (c == "x") and math.random(0, 15) or math.random(8, 11)
    return string.format("%x", v)
  end))
end

local Client = {}
Client.__index = Client

--- 클라이언트를 만든다.
-- opts.transport(payload_string) -> http_status|nil, body|nil, err|nil
-- opts.config     local_config.lua 값 (api_url 은 transport 가 쓴다)
-- opts.username, opts.password
-- opts.token      저장해 둔 토큰(선택)
-- opts.log        { debug=fn, info=fn, warn=fn } (선택)
-- opts.uuid       요청 ID 생성 함수(선택, 시험용)
function M.new(opts)
  assert(type(opts.transport) == "function", "transport 필요")
  assert(type(opts.config) == "table", "config 필요")
  local self = setmetatable({}, Client)
  self.transport = opts.transport
  self.config = opts.config
  self.username = opts.username
  self.password = opts.password
  self.token = opts.token
  self.log = opts.log or { debug = function() end, info = function() end, warn = function() end }
  self.uuid = opts.uuid or uuid4
  return self
end

--- 요청 봉투. miro_ha api._envelope 와 같은 모양.
function Client:envelope(api_type, sub_type, body, with_auth)
  local env = {
    uuid = self.uuid(),
    type = api_type,
    sub_type = sub_type,
    version = "v2",
    opt = {
      lang = "ko",
      os = "android",
      osVer = "13",
      appVer = self.config.app_version,
      timezone = "Asia/Seoul",
      phone = "smartthings-edge",
      device_id = self.config.device_id,
    },
    body = body or M.object(),
  }
  if with_auth and self.token then
    env.authorization = self.token
  end
  return env
end

--- 오류 객체. kind: network | http | parse | auth | api
local function err(kind, message, code)
  return { kind = kind, message = message, code = code }
end
M.err = err

--- 한 번 보낸다. 성공하면 결과 테이블, 실패하면 nil, 오류.
function Client:post(api_type, sub_type, body, with_auth)
  local payload = json.encode(self:envelope(api_type, sub_type, body, with_auth))
  local status, resp, terr = self.transport(payload)

  if not status then
    return nil, err("network", tostring(terr or "전송 실패"))
  end

  local data = (resp and #resp > 0) and json.decode(resp) or nil
  if status ~= 200 and type(data) ~= "table" then
    -- 원본 EdgeBridge 는 200 이 아니면 본문을 비워 돌려준다. 원인을 알 수 없다.
    -- (NAS 의 AEB Docker 판은 미로 서버의 오류 본문을 그대로 전달한다. 그 경우는 아래에서 처리)
    return nil, err("http", "HTTP " .. tostring(status), status)
  end
  if type(data) ~= "table" then
    return nil, err("parse", "예상치 못한 응답")
  end

  local result = (type(data.body) == "table") and data.body or data
  local error_obj = (type(data.error) == "table" and data.error)
    or (type(result.error) == "table" and result.error)
    or nil

  if status ~= 200 or result.result == false or error_obj then
    local code = error_obj and tonumber(error_obj.code) or nil
    local message = (error_obj and error_obj.message) or result.message or "요청 실패"
    if code and M.AUTH_ERROR_CODES[code] then
      return nil, err("auth", message, code)
    end
    return nil, err("api", message, code)
  end
  return result
end

--- 아이디·비밀번호로 로그인한다.
function Client:login()
  if not self.username or self.username == "" or not self.password or self.password == "" then
    return nil, err("auth", "미로 아이디·비밀번호가 설정되지 않음")
  end
  local body = {
    id = self.username,
    -- miro_ha 는 NFKD 정규화를 한다. 영문·숫자·기호 비밀번호면 결과가 같다.
    pass = self.password,
    auth_type = "android",
    auth_param = self.config.client_id,
    auth_description = { model = "smartthings-edge", osVer = "13", os = "android" },
  }
  local result, e = self:post("account", "login", body, false)
  if not result then
    -- 연결 문제는 그대로 돌려준다. 서버가 거절했으면 자격 증명 문제로 본다.
    if e.kind == "network" then return nil, e end
    return nil, err("auth", e.message, e.code)
  end
  if type(result.access_token) ~= "string" or result.access_token == "" then
    return nil, err("auth", "로그인 응답에 access_token 이 없음")
  end
  self.token = result.access_token
  self.log.info("미로 로그인 성공")
  return self.token
end

--- 토큰 갱신을 시도하고, 안 되면 재로그인한다.
function Client:reauth()
  if self.token then
    local result = self:post("account", "update_access_token",
      { auth_param = self.config.client_id }, true)
    if result and type(result.access_token) == "string" and result.access_token ~= "" then
      self.token = result.access_token
      self.log.debug("미로 토큰 갱신")
      return self.token
    end
  end
  return self:login()
end

--- 인증이 필요한 호출. 인증 오류(또는 원인을 모르는 HTTP 오류)면 한 번만
-- 토큰을 갱신하고 다시 보낸다.
function Client:call(api_type, sub_type, body)
  if not self.token then
    local _, e = self:login()
    if e then return nil, e end
  end

  local result, e = self:post(api_type, sub_type, body, true)
  if result then return result end
  if e.kind ~= "auth" and e.kind ~= "http" then
    return nil, e
  end

  local _, rerr = self:reauth()
  if rerr then return nil, rerr end
  return self:post(api_type, sub_type, body, true)
end

--- 등록된 기기 목록. serial -> {model, nickname, feature, ...}
function Client:get_devices()
  local result, e = self:call("account", "device_list", nil)
  if not result then return nil, e end
  return type(result.devices) == "table" and result.devices or {}
end

--- 상태 조회. sync=true 면 기기에 보고를 지시한다(느리고 실패할 수 있음).
-- timeout_ms 는 sync 일 때 서버가 기기를 기다리는 시간. AEB 전달 제한(원본 기본 5초)
-- 안에 끝나도록 짧게 잡는다.
function Client:query(serials, sync, timeout_ms)
  local body = {
    devices = serials,
    target = "all",
    ui_version = self.config.ui_version,
    temperature_unit = "C",
  }
  if sync then
    body.sync = true
    body.timeout = timeout_ms or 3000
  end
  local result, e = self:call("device", "query", body)
  if not result then return nil, e end
  return type(result.devices) == "table" and result.devices or {}
end

--- 제어 명령 하나를 보낸다. command 예: { Power = "On" }
function Client:execute(serial, command)
  local body = {
    devices = { [serial] = { command } },
    ui_version = self.config.ui_version,
    temperature_unit = "C",
  }
  return self:call("device", "execute", body)
end

return M
