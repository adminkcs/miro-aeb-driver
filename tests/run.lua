--- 시험 실행: 저장소 최상위에서 `lua tests/run.lua`
package.path = "./src/?.lua;./?.lua;" .. package.path
package.preload["st.json"] = function() return require "tests.json_stub" end

local T = require "tests.tiny"
local failed = 0

print("[단위 시험] humidifier.lua · miro_api.lua")
dofile("tests/test_units.lua")
failed = failed + T.run()

print("\n[흐름 시험] init.lua (허브 라이브러리 스텁)")
dofile("tests/test_driver.lua")
failed = failed + T.run()

os.exit(failed == 0 and 0 or 1)
