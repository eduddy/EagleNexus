# air_quality_ocr host tests

Host-side regression tests for the Lua scripts in
`application/edge_agent/fatfs_image/storage/skills/air_quality_ocr/`.

The scripts carry real logic that is worth testing away from hardware: pulling
JSON out of a free-form vision-model reply, rejecting implausible readings,
choosing the summary entity, and building the Home Assistant requests without
ever logging the access token.

These tests live here rather than inside the skill directory because every file
under `skills/<skill_id>/` is copied verbatim into the device filesystem image.

## Running

Needs `lua5.4` on the host. Nothing else, and no ESP-IDF.

```bash
lua5.4 tools/skill_tests/air_quality_ocr/test_read_air_quality.lua
lua5.4 tools/skill_tests/air_quality_ocr/test_configure_air_quality.lua
```

Each file prints one line per assertion and exits non-zero on the first
failing run. They can be run from any working directory.

## How it works

`stubs.lua` provides host stand-ins for the on-device Lua modules the scripts
require — `storage`, `camera`, `image`, `board_manager`, `capability`, and
`json` — then swaps the global `require` so the real skill scripts load
unmodified. `arg_schema` is not stubbed: the tests load the real
`components/lua_modules/lua_module_system/lib/arg_schema.lua`.

The stub `capability.call` records every `http_request` payload and returns a
scripted `inspect_image` reply, so a test can drive the whole
capture → OCR → validate → publish pipeline and then assert on exactly what
would have been sent to Home Assistant.

The stubs are only as faithful as the module READMEs they were written from.
They are a regression net for the skill's own logic, not a substitute for
running the skill on a board.
