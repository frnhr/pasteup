#!/bin/bash
# Makes the README images and the promo videos from the last takes (see take.sh). The caption bar is stacked below
# the recording, and nothing is drawn on top of it.
#
#   docs/demo.gif, docs/arrange.gif     README animations: 1600 px wide, shown at 800, so one point of the
#                                       screen is one pixel in the README and the text is sharp on Retina displays.
#   docs/picker.png, saved.png, settings.png
#   build/promo/pasteup-web.mp4         Web page: 1920 × 1080, 30 fps, with an end card, no audio track.
#   build/promo/pasteup-appstore.mp4    App Store preview: the same without the GitHub URL, H.264 High@4.0 at a
#                                       constant 11 Mbps (Apple asks for 10–12; a screen recording would come out
#                                       far lower), silent stereo AAC 256 kbps.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
promo="$root/build/promo"
ictool="/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool"

for scene in hero arrange stills; do
	[ -d "$promo/$scene" ] || { echo "compose: record $scene first (make promo-take)" >&2; exit 1; }
done
if [ ! -x "$promo/render" ] || [ "$root/Promo/render.swift" -nt "$promo/render" ]; then
	swiftc -swift-version 5 -O "$root/Promo/render.swift" -o "$promo/render"
fi

# The part of a recording that shows the scene, at a constant 60 fps. ScreenCaptureKit writes frames only when the
# screen changes, so a static end needs the last frame held.
scene_filter() {
	local start="$1" duration="$2"
	echo "fps=60:start_time=0,tpad=stop_mode=clone:stop_duration=5,trim=start=$start:duration=$duration,setpts=PTS-STARTPTS"
}

# animation <scene> <crop filter> <output.gif>
# hqdn3d evens out the video codec's invisible noise between frames, which would make the file a third larger.
animation() {
	local scene="$1" crop="$2" output="$3" timing start duration
	timing="$("$promo/render" bar "$promo/$scene/events.json" 800 1600 "$promo/$scene/bar.mov")"
	read -r start duration <<< "$timing"
	ffmpeg -y -v error -i "$promo/$scene/raw.mov" -i "$promo/$scene/bar.mov" -filter_complex "
		[0:v]$(scene_filter "$start" "$duration"),$crop,hqdn3d=0:0:3:3,format=gbrp,setsar=1[scene];
		[1:v]format=gbrp,setsar=1[bar];
		[scene][bar]vstack,fps=12.5,split[frames][copy];
		[copy]palettegen=stats_mode=full[palette];
		[frames][palette]paletteuse=dither=none:diff_mode=rectangle" \
		"$output"
}

# video <appstore|web> <output.mp4> <extra ffmpeg inputs and output options>...
video() {
	local variant="$1" output="$2" timing start duration
	shift 2
	timing="$("$promo/render" bar "$promo/hero/events.json" 1280 1920 "$promo/hero/bar-video.mov")"
	read -r start duration <<< "$timing"
	"$promo/render" card "$promo/icon.png" "$variant" 3.6 "$promo/card-$variant.mov"
	ffmpeg -y -v error -i "$promo/hero/raw.mov" -i "$promo/hero/bar-video.mov" -i "$promo/card-$variant.mov" "$@" \
		-filter_complex "
		[0:v]$(scene_filter "$start" "$duration"),crop=2560:1264:0:88,scale=1920:948:flags=lanczos,format=yuv420p,setsar=1[scene];
		[1:v]format=yuv420p,setsar=1[bar];
		[scene][bar]vstack,fps=30,settb=1/30[main];
		[2:v]format=yuv420p,setsar=1,fps=30,settb=1/30[card];
		[main][card]xfade=duration=0.5:offset=$(LC_ALL=C awk "BEGIN { print $duration - 0.5 }"),format=yuv420p,setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709:range=tv[video]" \
		-map "[video]" -r 30 -movflags +faststart "$output"
}

animation hero crop=1600:1152:480:152 "$root/docs/demo.gif"
animation arrange null "$root/docs/arrange.gif"
cp "$promo"/stills/{picker,saved,settings}.png "$root/docs/"

"$ictool" "$root/Pasteup/AppIcon.icon" --export-image --output-file "$promo/icon.png" \
	--platform macOS --rendition Default --width 512 --height 512 --scale 1 >/dev/null
video web "$promo/pasteup-web.mp4" \
	-c:v libx264 -profile:v high -preset slow -crf 18 -an
video appstore "$promo/pasteup-appstore.mp4" \
	-f lavfi -i anullsrc=channel_layout=stereo:sample_rate=48000 -map 3:a -shortest \
	-c:v libx264 -profile:v high -level:v 4.0 -preset slow -b:v 11M -minrate 11M -maxrate 11M -bufsize 11M \
	-x264-params nal-hrd=cbr -g 60 \
	-c:a aac_at -aac_at_mode cbr -b:a 256k -ar 48000 -ac 2

du -h "$root"/docs/*.{gif,png} "$promo"/pasteup-*.mp4
