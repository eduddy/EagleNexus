-- Host-side tests for the air_quality_ocr skill scripts.
-- Run with: lua5.4 test_read_air_quality.lua
-- The repo root is derived from this file's own path, so the tests can be run
-- from any working directory.

local function repo_root()
  local here = string.match(arg[0], "^(.*)[/\\][^/\\]+$") or "."
  return here .. "/../../.."
end

local S = dofile(repo_root() .. "/tools/skill_tests/air_quality_ocr/stubs.lua")
local REPO = repo_root()
local ARG_SCHEMA = REPO .. "/components/lua_modules/lua_module_system/lib/arg_schema.lua"
local SCRIPT = REPO .. "/application/edge_agent/fatfs_image/storage/skills/air_quality_ocr/scripts/read_air_quality.lua"
S.install(ARG_SCHEMA)

local passed, failed = 0, 0
local function check(label, cond, detail)
  if cond then passed = passed + 1; print("  ok   " .. label)
  else failed = failed + 1; print("  FAIL " .. label .. (detail and ("  -> " .. tostring(detail)) or "")) end
end

local function run_case(name, opts)
  print("\n== " .. name)
  S.ocr_reply = opts.reply
  S.http_status = opts.http_status or 200
  S.posts = {}
  S.files["/data/config/air_quality_ocr.json"] = opts.config
  _G.args = opts.args or {}
  local out = {}
  local real_print = print
  _G.print = function(...) local t = {} for i, v in ipairs({...}) do t[i] = tostring(v) end out[#out+1] = table.concat(t, "\t") end
  local ok, err = pcall(dofile, SCRIPT)
  _G.print = real_print
  return ok, err, table.concat(out, "\n")
end

local CONFIG = S.json.encode({
  base_url = "http://ha.local:8123/", token = "secret-token-value",
  entity_prefix = "sensor.bedroom_air_quality",
  friendly_name_prefix = "Bedroom Air Quality", area = "Bedroom", timeout_ms = 15000,
})

-- 1. Clean JSON reply, full publish
local ok, err, log = run_case("clean reply publishes every entity", {
  reply = '{"aqi": 42, "pm25": 12, "co2": 780, "temperature_c": 21.5, "humidity_pct": 48}',
  config = CONFIG,
})
check("script succeeded", ok, err)
check("5 readings + 1 summary posted", #S.posts == 6, #S.posts)
local urls = {}
for _, p in ipairs(S.posts) do urls[#urls+1] = p.url end
check("summary entity posted", (function() for _,u in ipairs(urls) do if u == "http://ha.local:8123/api/states/sensor.bedroom_air_quality" then return true end end end)(), table.concat(urls, " "))
check("pm25 entity posted", (function() for _,u in ipairs(urls) do if string.find(u, "_pm25$") then return true end end end)())
check("trailing slash stripped from base_url", not string.find(urls[1] or "", "8123//"), urls[1])
check("bearer header set", S.posts[1].headers.Authorization == "Bearer secret-token-value")
check("token never printed", not string.find(log, "secret-token-value", 1, true))
local summary
for _, p in ipairs(S.posts) do if p.url:match("air_quality$") then summary = S.json.decode(p.body) end end
check("summary state is AQI", summary and summary.state == "42", summary and summary.state)
check("summary carries co2 attribute", summary and summary.attributes.co2 == 780)
check("integer formatted without decimals", (function() for _,p in ipairs(S.posts) do if p.url:match("_co2$") then return S.json.decode(p.body).state == "780" end end end)())
check("float keeps one decimal", (function() for _,p in ipairs(S.posts) do if p.url:match("_temperature$") then return S.json.decode(p.body).state == "21.5" end end end)())

-- 2. Prose + code fence wrapper
ok, err, log = run_case("code fence and prose are tolerated", {
  reply = 'Sure! Here is what I can read:\n```json\n{"pm25": 8, "co2": 611}\n```\nHope that helps.',
  config = CONFIG,
})
check("script succeeded", ok, err)
check("2 readings + summary", #S.posts == 3, #S.posts)
check("summary falls back to pm25", (function() for _,p in ipairs(S.posts) do if p.url:match("air_quality$") then
  local b = S.json.decode(p.body); return b.state == "8" and b.attributes.summary_of == "pm25" end end end)())

-- 3. Out-of-range values dropped
ok, err, log = run_case("implausible values are dropped", {
  reply = '{"pm25": 12, "co2": 99999, "humidity_pct": 480, "temperature_c": 22}',
  config = CONFIG,
})
check("script succeeded", ok, err)
check("only pm25 + temperature + summary posted", #S.posts == 3, #S.posts)
check("warned about co2", string.find(log, "dropped implausible reading co2") ~= nil)
check("warned about humidity", string.find(log, "dropped implausible reading humidity_pct") ~= nil)
check("no co2 entity posted", (function() for _,p in ipairs(S.posts) do if p.url:match("_co2$") then return false end end return true end)())

-- 4. Nothing legible
ok, err, log = run_case("unreadable panel errors out", {
  reply = '{"pm25": null, "co2": null}', config = CONFIG,
})
check("script failed", not ok)
check("error names the cause", tostring(err):find("no readings could be read") ~= nil, err)

-- 5. Non-JSON reply
ok, err, log = run_case("non-JSON reply errors out", {
  reply = "I cannot make out any numbers on this display.", config = CONFIG,
})
check("script failed", not ok)
check("error names the cause", tostring(err):find("did not return a JSON object") ~= nil, err)

-- 6. publish=false skips HA entirely (and needs no config)
S.files["/data/config/air_quality_ocr.json"] = nil
ok, err, log = run_case("publish=false reads without config", {
  reply = '{"pm25": 15}', config = nil, args = { publish = false },
})
check("script succeeded without config file", ok, err)
check("no HTTP calls made", #S.posts == 0, #S.posts)
check("readings still reported", string.find(log, "readings: pm25=15") ~= nil, log)

-- 7. Missing config with publish=true is a clear error
ok, err, log = run_case("missing config is a clear error", {
  reply = '{"pm25": 15}', config = nil,
})
check("script failed", not ok)
check("error points at configure script", tostring(err):find("configure_air_quality.lua") ~= nil, err)

-- 8. HA rejects everything
ok, err, log = run_case("HA 401 surfaces as an error", {
  reply = '{"pm25": 15}', config = CONFIG, http_status = 401,
})
check("script failed", not ok)
check("error mentions allowlist/token", tostring(err):find("search_http_allowlist") ~= nil, err)
check("token not leaked in log", not string.find(log, "secret-token-value", 1, true))

-- 9. transport-level failure
ok, err, log = run_case("transport failure surfaces", {
  reply = '{"pm25": 15}', config = CONFIG, http_status = "transport",
})
check("script failed", not ok)
check("token not leaked in log", not string.find(log, "secret-token-value", 1, true))

-- 10. camera always closed
check("every camera open is matched by a close", S.camera_opened == S.camera_closed,
  string.format("opened=%d closed=%d", S.camera_opened, S.camera_closed))
check("camera opened on the 8 runs that got past config", S.camera_opened == 8, S.camera_opened)

print(string.format("\n===== %d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
