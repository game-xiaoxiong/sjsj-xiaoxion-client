#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

MXMLC="${MXMLC:-$HOME/SDKs/flex416/bin/mxmlc}"
PLAYERGLOBAL="${PLAYERGLOBAL:-$HOME/SDKs/playerglobal32_0.swc}"
JRE8="$HOME/SDKs/jre8/jdk8u504-b01-jre/bin"

# mxmlc 依赖 java，若 PATH 里没有则尝试本机 JRE8
if ! command -v java >/dev/null 2>&1 && [ -x "$JRE8/java" ]; then
  export PATH="$JRE8:$PATH"
fi

if [ ! -f "$MXMLC" ]; then
  echo "mxmlc not found: $MXMLC" >&2
  echo "安装 Apache Flex SDK 后设置 MXMLC=/path/to/mxmlc" >&2
  exit 1
fi
if [ ! -f "$PLAYERGLOBAL" ]; then
  echo "playerglobal not found: $PLAYERGLOBAL" >&2
  echo "下载 https://fpdownload.macromedia.com/get/flashplayer/updaters/32/playerglobal32_0.swc 后设置 PLAYERGLOBAL=" >&2
  exit 1
fi

# 注入构建时间到代码中
BUILD_TIME=$(date "+%Y-%m-%d %H:%M:%S")
sed -i "s/__BUILD_TIME__/$BUILD_TIME/g" farm/HudPanel.as

mkdir -p dist
"$MXMLC" \
  -load-config= \
  -o dist/hook.swf \
  -swf-version=11 \
  -external-library-path+="$PLAYERGLOBAL" \
  -debug=false \
  -optimize=true \
  -includes+=mythkF5 \
  -includes+=mythkF9 \
  -includes+=SoulUpgradeAuto \
  Hook.as

echo "built: $(pwd)/dist/hook.swf ($(wc -c < dist/hook.swf | tr -d ' ') bytes)"
echo "build time: $BUILD_TIME"
