-- Run from the repository root:  lua5.1 tests/run.lua
package.path = "./tests/?.lua;" .. package.path
local H = require("harness")

local files = {
    "tests/test_util_protocol.lua",
    "tests/test_rollparser.lua",
    "tests/test_session.lua",
    "tests/test_stats.lua",
    "tests/test_comm_hub.lua",
    "tests/test_deathroll.lua",
    "tests/test_slash.lua",
    "tests/test_minimap.lua",
    "tests/test_names.lua",
    "tests/test_wagers.lua",
    "tests/test_blackjack.lua",
    "tests/test_style.lua",
    "tests/test_ui_smoke.lua",
}

for _, file in ipairs(files) do
    H.current = file
    local chunk = assert(loadfile(file))
    chunk(H)
end

print(string.format("%d passed, %d failed", H.passed, H.failures))
if H.failures > 0 then os.exit(1) end
