#!/bin/bash
# lib/sdl3 test, headless (SDL's dummy video and audio drivers): passes when it prints its final
# "sdl3_test: N checks passed" line and exits 0.
cd "$(dirname "$0")/../.."
out=$(SDL_VIDEO_DRIVER=dummy SDL_AUDIO_DRIVER=dummy ./quartz tests/sdl3/sdl3_test.qz 2>&1); rc=$?
echo "$out" | tail -3
if [ $rc -ne 0 ] || ! grep -q "checks passed" <<< "$out"; then echo "FAIL tests/sdl3 (exit $rc)"; exit 1; fi
