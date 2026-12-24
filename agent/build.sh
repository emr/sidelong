#!/bin/bash
# Builds the agent for every system it runs on, into build/agent. Needs Go. No C compiler, so any computer can build all.
set -euo pipefail
cd "$(dirname "$0")"
OUT=../build/agent
rm -rf "$OUT"
mkdir -p "$OUT"
FLAGS="-s -w -X main.version=$(cat ../VERSION)"
export CGO_ENABLED=0
for arch in amd64 arm64; do
  GOOS=linux GOARCH=$arch go build -trimpath -ldflags "$FLAGS" -o "$OUT/sidelong-agent-linux-$arch" .
  GOOS=windows GOARCH=$arch go build -trimpath -ldflags "$FLAGS" -o "$OUT/sidelong-agent-windows-$arch.exe" .
  # The same program without a console window, for the background.
  GOOS=windows GOARCH=$arch go build -trimpath -ldflags "$FLAGS -H windowsgui" -o "$OUT/sidelong-agentw-windows-$arch.exe" .
done
ls -l "$OUT"
