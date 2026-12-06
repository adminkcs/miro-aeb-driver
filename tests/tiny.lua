--- 아주 작은 시험 도구.
local M = { cases = {} }

function M.case(name, fn) M.cases[#M.cases + 1] = { name = name, fn = fn } end

local function dump(v, depth)
  depth = depth or 0
  if type(v) ~= "table" then return type(v) == "string" and string.format("%q", v) or tostring(v) end
  if depth > 4 then return "{...}" end
  local keys = {}
  for k in pairs(v) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  local parts = {}
  for _, k in ipairs(keys) do parts[#parts + 1] = tostring(k) .. "=" .. dump(v[k], depth + 1) end
  return "{" .. table.concat(parts, ", ") .. "}"
end
M.dump = dump

function M.eq(a, b, msg)
  if a ~= b then error(string.format("기대 %s, 실제 %s %s", dump(b), dump(a), msg or ""), 2) end
end

function M.same(a, b, msg)
  if dump(a) ~= dump(b) then error(string.format("기대 %s\n      실제 %s %s", dump(b), dump(a), msg or ""), 2) end
end

function M.ok(v, msg)
  if not v then error("참이어야 함 " .. tostring(msg or ""), 2) end
end

function M.run()
  local failed = 0
  for _, c in ipairs(M.cases) do
    local ok, e = pcall(c.fn)
    if ok then print("  통과  " .. c.name)
    else failed = failed + 1; print("  실패  " .. c.name .. "\n        " .. tostring(e)) end
  end
  print(string.format("\n%d건 중 %d건 통과", #M.cases, #M.cases - failed))
  M.cases = {}
  return failed
end

return M
