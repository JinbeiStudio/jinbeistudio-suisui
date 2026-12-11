# CB1 on the Mac (experiment, git-ignored)

CB1's player-led (LLDV) Dolby Vision mapping, built for macOS, to test it against the LG's own player offline.

- `CB1/`: clone of github.com/CroqueMr/CB1. Update: `git -C CB1 pull`, then `./build-deps.sh` (rebuilds only when
  CB1's commit or lock file changed; `--force` to rebuild anyway).
- `build-deps.sh`: fetches the FFmpeg and libplacebo sources pinned in `CB1/config/dependencies.json`, checks their
  SHA-256, applies CB1's patches then ours (`patches/<lib>/jinbei-*.patch`), builds into `prefix/` (Vulkan through
  MoltenVK; xxhash off, jinja2 from `pydeps/`).
- `patches/libplacebo/jinbei-0001-render-params-cb1-tone.patch`: lets `pl_render_params` carry CB1's tone plan
  (`cb1_tone_map`, `cb1_tone_shape`) into the renderer's main colour mapping, as mpv would need.
- `tools/cb1-plan.c` → `bin/cb1-plan <file> [peak]`: CB1's decision per scene (curve, L1, trims).
- `tools/render-frame.c` → `bin/render-frame <file> <s> <bt2390|st2094-10|cb1> <peak> <out.rgb48>`: headless
  libplacebo render (needs `VK_ICD_FILENAMES` pointing at MoltenVK's ICD json).
- `tools/offline-compare.py`: renders the reference frames, learns the LG's response from today's BT.2390 renders and
  their real captures (`~/Movies/dv-test/comparisons/captures`), validates it on ST 2094-10, predicts and scores CB1.
  Run with `env -u PYTHONHOME -u PYTHONPATH python3 -I tools/offline-compare.py` (numpy in `pydeps/`).

- `build-tools.sh`: re-extracts CB1's player-led hook (`tools/extract-player-led.py` → `gen/`) from
  `CB1/src/dvbridge_render.c` and builds `bin/cb1-plan` and `bin/render-frame`. Mode `cb1exact` = CB1's exact
  rebuild (`cb1_master_reconstruct`) + that hook (`tools/cb1_player_led_mac.c`), at the film's native size.

Update after a CB1 release: `git -C CB1 pull && ./build-deps.sh && ./build-tools.sh`, then rerun
`tools/offline-compare.py` (delete `work/*.rgb48` first to re-render).
