#!/bin/bash
# The pictures of the generated provider: drawn by ffmpeg, no real footage.  usage: clips.sh <empty folder>
set -e
cd "$1"
V="-c:v libx264 -preset veryfast -pix_fmt yuv420p -g 50 -b:v 2500k"
A="-c:a aac -b:a 96k -ac 2"
i=0
for C in "0x1a2a6c:0xb21f1f:0xfdbb2d" "0x0f2027:0x2c5364:0x7fd1ae" "0x41295a:0x2f0743:0xff9a8b" "0x000428:0x004e92:0xc6ffdd" "0x134e5e:0x71b280:0xfff1c1" "0x3a1c71:0xd76d77:0xffaf7b"; do
  IFS=: read -r c0 c1 c2 <<< "$C"
  SIZE=1280x720; [ $i = 3 ] && SIZE=960x720      # one channel in 4:3, to see that its shape is kept
  ffmpeg -v error -f lavfi -i "gradients=s=$SIZE:r=25:n=3:c0=$c0:c1=$c1:c2=$c2:speed=0.02:type=spiral:seed=$((i + 3)):d=40" \
    -f lavfi -i "sine=frequency=$((220 + i * 55)):duration=40" -af volume=0.05 $V $A -f mpegts live$i.ts
  i=$((i + 1))
done
ffmpeg -v error -f lavfi -i "gradients=s=1920x804:r=25:n=4:speed=0.03:type=radial:seed=9:d=120" -f lavfi -i "sine=frequency=200:duration=120" -af volume=0.05 $V $A -movflags +faststart film.mp4
for p in 0 1 2 3 4 5 6 7; do ffmpeg -v error -f lavfi -i "gradients=s=400x600:n=3:type=linear:seed=$((p + 20))" -frames:v 1 poster$p.jpg; done
ls
