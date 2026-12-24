#!/bin/zsh
# render.sh preview | still | full | constellations
set -e
cd "$(dirname "$0")"
xcrun swiftc --version >/dev/null 2>&1 || export DEVELOPER_DIR=/Library/Developer/CommandLineTools   # if Xcode is installed but not set up yet, use the Command Line Tools
[[ -x silver && -x galaxy && -x trim ]] || ./build.sh
# 1. The sky: worked out from the numbers in measured/, a few seconds.
if ! [[ -f build/sky.rgb9e5 && -f build/stars.bin && -f build/gas.rg16f && -z $(find galaxy.metal galaxy.swift measured -newer build/sky.rgb9e5) ]]; then ./galaxy all; fi
# 2. The video.
long() {   # file name, extra options
  # The encoder's first frames are soft, so start 5 seconds before the loop does and cut that part off afterwards.
  caffeinate -i ./silver --w 4096 --h 2304 --from 56400 --frames 58800 --mbps ${MBPS:-50} --duty ${DUTY:-0.8} --out unfinished-long-$1 ${@:2}
  ./trim unfinished-long-$1 unfinished-$1 1200; rm -f unfinished-long-$1*(N)
  python3 marks.py unfinished-$1   # lets macOS use every frame as it eases the video to a stop
  mv unfinished-$1 $1; rm -f unfinished-$1.sb-*(N); echo "finished $1"
}
case "$1" in
  preview) ./silver --w 2560 --h 1440 --fps 60 --duty ${DUTY:-0.8} --from ${FROM:-0} --frames 720 --mbps ${MBPS:-6} --out silver-river-preview-1440p.mov; rm -f silver-river-preview-1440p.mov.sb-*(N) ;;
  still)   ./silver --w 5120 --h 2880 --phases ${PHASE:-0} --png silver-river-still-5k.png ;;
  full)    long silver-river-4k-240fps.mov ;;
  constellations) long silver-river-constellations-4k-240fps.mov --lines ${LINES_OPACITY:-0.3} ;;
  *) echo "usage: ./render.sh preview | still | full | constellations"; exit 1 ;;
esac
