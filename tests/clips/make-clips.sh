#!/bin/zsh
# Makes the test clips: a few seconds of ffmpeg's test pattern in 10-bit HEVC with generated Dolby Vision metadata
# (dovi_tool), so tests need no film extract. Output: ./out/<profile>-<size>.mkv. Needs Homebrew's ffmpeg (with
# libx265), dovi_tool and mkvtoolnix.
set -euo pipefail
cd ${0:A:h}
mkdir -p out work
ffmpeg=$(brew --prefix)/bin/ffmpeg
clip() { # name profile width height seconds [fps [transfer]]
  local name=$1 profile=$2 w=$3 h=$4 secs=$5 fps=${6:-24} trc=${7:-smpte2084}
  local frames=$(( (secs * ${fps%%/*} + ${${fps#*/}:-1} - 1) / ${${fps#*/}:-1} ))
  [[ $fps == */* ]] || frames=$(( secs * fps ))
  [[ -f out/$name.mkv ]] && return
  # Profile 5 carries IPT in the base layer; the pattern is just numbers to the engine, which is all a test needs.
  $ffmpeg -loglevel error -y -f lavfi -i "testsrc2=s=${w}x${h}:r=$fps,format=yuv420p10le" -t $secs \
    -c:v libx265 -preset ultrafast -x265-params "log-level=error:colorprim=bt2020:transfer=$trc:colormatrix=bt2020nc:repeat-headers=1" \
    -f hevc work/$name.hevc
  cat > work/$name.json <<JSON
{"cm_version": "V40", "profile": "$profile", "length": $frames,
 "level6": {"max_display_mastering_luminance": 1000, "min_display_mastering_luminance": 1,
            "max_content_light_level": 1000, "max_frame_average_light_level": 400},
 "default_metadata_blocks": [{"Level1": {"min_pq": 0, "max_pq": 2081, "avg_pq": 1229}},
                             {"Level5": {"active_area_left_offset": 0, "active_area_right_offset": 0,
                                         "active_area_top_offset": 0, "active_area_bottom_offset": 0}}]}
JSON
  dovi_tool generate -j work/$name.json -o work/$name.rpu >/dev/null
  dovi_tool inject-rpu -i work/$name.hevc --rpu-in work/$name.rpu -o work/$name-dv.hevc >/dev/null
  mkvmerge -q -o out/$name.mkv --default-duration 0:${fps}fps work/$name-dv.hevc
  echo "made out/$name.mkv"
}
clip p81-2160 8.1 3840 2160 3
clip p81-1080 8.1 1920 1080 3
clip p5-2160 5 3840 2160 3
clip p84-2160 8.4 3840 2160 3 24 arib-std-b67
# dovi_tool makes no 8.2 metadata: 8.1's over an SDR-labelled picture, which is what the engine reads for 8.2.
clip p82-2160 8.1 3840 2160 3 24 bt709
# Frame rates: films (23.976, 25), TV (29.97) and smooth video (50, 59.94).
clip p81-2160-23976 8.1 3840 2160 3 24000/1001
clip p81-2160-25 8.1 3840 2160 3 25
clip p81-2160-2997 8.1 3840 2160 3 30000/1001
clip p81-1080-50 8.1 1920 1080 3 50
clip p81-1080-5994 8.1 1920 1080 3 60000/1001
# With Dolby Digital Plus sound (Atmos-style passthrough), and with chroma sited top-left (as UHD Blu-ray).
[[ -f out/p81-2160-eac3.mkv ]] || $ffmpeg -loglevel error -y -i out/p81-2160.mkv -f lavfi -i "sine=f=440:d=3" \
  -map 0:v -map 1:a -c:v copy -c:a eac3 -b:a 384k -ac 6 out/p81-2160-eac3.mkv
if [[ ! -f out/p81-2160-topleft.mkv ]]; then
  $ffmpeg -loglevel error -y -f lavfi -i "testsrc2=s=3840x2160:r=24,format=yuv420p10le" -t 2 -c:v libx265 -preset ultrafast \
    -x265-params "log-level=error:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc:chromaloc=2:repeat-headers=1" \
    -f hevc work/tl.hevc
  cat > work/tl.json <<JSON
{"cm_version": "V40", "profile": "8.1", "length": 48,
 "level6": {"max_display_mastering_luminance": 1000, "min_display_mastering_luminance": 1,
            "max_content_light_level": 1000, "max_frame_average_light_level": 400},
 "default_metadata_blocks": [{"Level1": {"min_pq": 0, "max_pq": 2081, "avg_pq": 1229}}]}
JSON
  dovi_tool generate -j work/tl.json -o work/tl.rpu >/dev/null
  dovi_tool inject-rpu -i work/tl.hevc --rpu-in work/tl.rpu -o work/tl-dv.hevc >/dev/null
  mkvmerge -q -o out/p81-2160-topleft.mkv --default-duration 0:24p work/tl-dv.hevc
fi
# And one without Dolby Vision, which must play as usual.
# Match content: HDR10 without Dolby Vision, at 25 fps (the TV's HDR10 mode at 25 or 50 Hz).
[[ -f out/hdr10-25.mkv ]] || $ffmpeg -loglevel error -y -f lavfi -i "testsrc2=s=1920x1080:r=25,format=yuv420p10le" -t 2 \
  -c:v libx265 -preset ultrafast -x265-params "log-level=error:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc" \
  -color_primaries bt2020 -color_trc smpte2084 -colorspace bt2020nc out/hdr10-25.mkv
[[ -f out/plain.mkv ]] || $ffmpeg -loglevel error -y -f lavfi -i "testsrc2=s=1920x1080:r=24" -t 2 -c:v libx264 \
  -preset ultrafast out/plain.mkv
rm -rf work
