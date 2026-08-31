-- Host-side tests for the air_quality_ocr skill scripts.
-- Run with: lua5.4 test_configure_air_quality.lua
-- The repo root is derived from this file's own path, so the tests can be run
-- from any working directory.

local function repo_root()
  local here = string.match(arg[0], "^(.*)[/\\][^/\\]+$") or "."
  return here .. "/../../.."
end

local S = dofile(repo_root() .. "/tools/skill_tests/air_quality_ocr/stubs.lua")
local REPO = repo_root()
local SCRIPT = REPO .. "/application/edge_agent/fatfs_image/storage/skills/air_quality_ocr/scripts/configure_air_quality.lua"
S.install(REPO .. "/components/lua_modules/lua_module_system/lib/arg_schema.lua")

local passed, failed = 0, 0
local function check(label, cond, detail)
  if cond then passed = passed + 1; print("  ok   " .. label)
  else failed = failed + 1; print("  FAIL " .. label .. (detail and ("  -> " .. tostring(detail)) or "")) end
end

local function run_case(name, a, status)
  print("\n== " .. name)
  S.http_status = status or 200
  S.posts = {}
  S.files["/data/config/air_quality_ocr.json"] = nil
  _G.args = a
  local out = {}
  local real_print = print
  _G.print = function(...) local t = {} for i, v in ipairs({...}) do t[i] = tostring(v) end out[#out+1] = table.concat(t, "\t") end
  local ok, err = pcall(dofile, SCRIPT)
  _G.print = real_print
  return ok, err, table.concat(out, "\n")
end

local TOKEN = "eyJhbGciOi-super-secret"

local ok, err, log = run_case("happy path saves and verifies",
  { base_url = "http://ha.local:8123/", token = TOKEN })
check("succeeded", ok, err)
local saved = S.files["/data/config/air_quality_ocr.json"]
check("config file written", saved ~= nil)
local cfg = saved and S.json.decode(saved)
check("trailing slash stripped", cfg and cfg.base_url == "http://ha.local:8123", cfg and cfg.base_url)
check("token stored", cfg and cfg.token == TOKEN)
check("defaults applied", cfg and cfg.entity_prefix == "sensor.bedroom_air_quality" and cfg.area == "Bedroom")
check("token never printed", not string.find(log, TOKEN, 1, true))
check("verify hit /api/", S.posts[1] and S.posts[1].url == "http://ha.local:8123/api/", S.posts[1] and S.posts[1].url)
check("verify used GET", S.posts[1] and S.posts[1].method == "GET")
check("reported reachable", string.find(log, "API reachable") ~= nil)

ok, err, log = run_case("401 fails with a token hint",
  { base_url = "http://ha.local:8123", token = TOKEN }, 401)
check("failed", not ok)
check("mentions token", tostring(err):find("token") ~= nil or log:find("token was rejected") ~= nil, err)
check("config still saved for editing", S.files["/data/config/air_quality_ocr.json"] ~= nil)
check("token never printed", not string.find(log, TOKEN, 1, true))

ok, err, log = run_case("404 fails with the status",
  { base_url = "http://ha.local:8123", token = TOKEN }, 404)
check("failed", not ok)
check("names allowlist remedy", tostring(err):find("search_http_allowlist") ~= nil, err)

ok, err = run_case("base_url with /api is rejected",
  { base_url = "http://ha.local:8123/api", token = TOKEN })
check("failed", not ok)
check("explains why", tostring(err):find("without /api") ~= nil, err)

ok, err = run_case("non-http base_url is rejected",
  { base_url = "ha.local:8123", token = TOKEN })
check("failed", not ok)
check("explains why", tostring(err):find("http:// or https://") ~= nil, err)

ok, err = run_case("bad entity_prefix is rejected",
  { base_url = "http://ha.local:8123", token = TOKEN, entity_prefix = "Bedroom Air" })
check("failed", not ok)
check("explains the shape", tostring(err):find("sensor.bedroom_air_quality") ~= nil, err)

ok, err = run_case("non-sensor domain is rejected",
  { base_url = "http://ha.local:8123", token = TOKEN, entity_prefix = "binary_sensor.bedroom_aq" })
check("failed", not ok)
check("requires sensor.", tostring(err):find("must start with 'sensor%.'") ~= nil, err)

ok, err = run_case("missing token is rejected", { base_url = "http://ha.local:8123" })
check("failed", not ok)
check("names the arg", tostring(err):find("args.token is required") ~= nil, err)

ok, err = run_case("missing base_url is rejected", { token = TOKEN })
check("failed", not ok)
check("names the arg", tostring(err):find("args.base_url is required") ~= nil, err)

ok, err, log = run_case("verify=false skips the network check",
  { base_url = "http://ha.local:8123", token = TOKEN, verify = false })
check("succeeded", ok, err)
check("no HTTP call", #S.posts == 0, #S.posts)
check("config written", S.files["/data/config/air_quality_ocr.json"] ~= nil)

ok, err, log = run_case("custom prefix and area are honoured",
  { base_url = "https://ha.example.com", token = TOKEN,
    entity_prefix = "sensor.guest_room_air", friendly_name_prefix = "Guest Room Air", area = "Guest Room" })
check("succeeded", ok, err)
cfg = S.json.decode(S.files["/data/config/air_quality_ocr.json"])
check("prefix stored", cfg.entity_prefix == "sensor.guest_room_air", cfg.entity_prefix)
check("area stored", cfg.area == "Guest Room")

print(string.format("\n===== %d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
