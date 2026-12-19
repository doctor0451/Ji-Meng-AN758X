#!/bin/bash
# ================================================================
# diy-part3.sh —— 补充插件 / 主题 / Docker 支持
# 运行目录：ponwrt 源码根目录
# 执行时机：diy-part1.sh 之后、diy-part2.sh 之前
#
# 开关（环境变量覆盖）：
#   INSTALL_PLUGINS      : true  (plugin.txt 里的插件，默认装)
#   INSTALL_CARBON       : true  (luci-theme-carbon，默认装)
#   DOCKER_KERNEL_ENABLED: true  (Docker 内核支持，仅编内核模块，默认开)
#   DOCKER_APPS_ENABLED  : false (Docker 用户态软件，默认关)
# ================================================================
set -euo pipefail

PKG_DIR="package/custom"
mkdir -p "$PKG_DIR"

: "${INSTALL_PLUGINS:=true}"
: "${INSTALL_CARBON:=true}"
: "${DOCKER_KERNEL_ENABLED:=true}"
: "${DOCKER_APPS_ENABLED:=false}"

# plugin.txt 定位：优先脚本同目录，其次 GITHUB_WORKSPACE
PLUGIN_FILE="$(dirname "$0")/plugin.txt"
[ -f "$PLUGIN_FILE" ] || PLUGIN_FILE="${GITHUB_WORKSPACE:-.}/plugin.txt"
[ -f "$PLUGIN_FILE" ] || { echo "::error::plugin.txt 不存在（找过 $(dirname "$0")/plugin.txt 和 ${GITHUB_WORKSPACE:-.}/plugin.txt）"; exit 1; }

echo "=========================================="
echo "diy-part3.sh 开始"
echo "  插件=$INSTALL_PLUGINS  Carbon=$INSTALL_CARBON"
echo "  Docker内核=$DOCKER_KERNEL_ENABLED  Docker用户态=$DOCKER_APPS_ENABLED"
echo "=========================================="

clone() {  # clone <url> <dir> [branch]
  local url="$1" dir="$2" br="${3:-}"
  [ -d "$dir" ] && { echo "已存在，跳过: $dir"; return 0; }
  echo "--- git clone $url -> $dir ---"
  if [ -n "$br" ]; then
    git clone --depth 1 -b "$br" "$url" "$dir" 2>&1 | tail -3
  else
    git clone --depth 1 "$url" "$dir" 2>&1 | tail -3
  fi
  [ -d "$dir" ] && { echo "✅ 克隆成功: $dir"; return 0; }
  echo "::error::克隆失败: $url"
  return 1
}

# 把 CONFIG_PACKAGE_<pkg>=y 写入 .config（去重：先删旧行）
enable_pkg() {
  local pkg="$1"
  sed -i "/^CONFIG_PACKAGE_${pkg}=/d; /^# CONFIG_PACKAGE_${pkg} is not set/d" .config 2>/dev/null || true
  echo "CONFIG_PACKAGE_${pkg}=y" >> .config
  echo "  ✅ ${pkg}=y"
}

# 强制剔除包（当网页选择 false 时，防止被其他配置意外带出）
disable_pkg() {
  local pkg="$1"
  sed -i "/^CONFIG_PACKAGE_${pkg}=/d; /^# CONFIG_PACKAGE_${pkg} is not set/d" .config 2>/dev/null || true
  echo "# CONFIG_PACKAGE_${pkg} is not set" >> .config
  echo "  ❌ ${pkg} is not set"
}

# 把 CONFIG_<sym>=y 写入 .config（内核符号，去重：先删旧行）
enable_kernel_sym() {
  local sym="$1"
  sed -i "/^CONFIG_${sym}=/d; /^# CONFIG_${sym} is not set/d" .config 2>/dev/null || true
  echo "CONFIG_${sym}=y" >> .config
  echo "  ✅ CONFIG_${sym}=y"
}

# ---------------------------------------------------------
# 1. 解析 plugin.txt
# ---------------------------------------------------------
declare -A BIN_MAP=(
  [usteer]="usteer"
  [btop]="btop"
)

parse_and_enable() {
  local section="" raw line pkg
  while IFS= read -r raw; do
    line="${raw%%#*}"
    # 用 sed 去首尾空白，避免 xargs 对引号/反斜杠的解析副作用
    line="$(printf '%s' "$line" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
    [ -z "$line" ] && continue

    case "$line" in
      *luci插件*) section="luci" ; continue ;;
      *插件*)     section="bin"  ; continue ;;
      *主题*)     section="theme"; continue ;;
    esac

    case "$section" in
      luci)
        pkg="${BIN_MAP[$line]:-luci-app-$line}"
        enable_pkg "$pkg"
        ;;
      bin)
        pkg="${BIN_MAP[$line]:-$line}"
        enable_pkg "$pkg"
        ;;
      theme)
        case "$line" in
          Argon)  enable_pkg "luci-theme-argon" ;;
          Carbon) : ;;
          *)      echo "::warning::未知主题: $line" ;;
        esac
        ;;
      *)
        echo "::warning::未识别分类行: $line"
        ;;
    esac
  done < "$PLUGIN_FILE"
}

if [ "$INSTALL_PLUGINS" = "true" ]; then
  echo "--- 解析 plugin.txt ---"
  parse_and_enable
fi

# ---------------------------------------------------------
# 2. luci-theme-carbon（唯一需要 clone 的，根目录即包）
# ---------------------------------------------------------
if [ "$INSTALL_CARBON" = "true" ]; then
  if ! clone https://github.com/mrjoechen/luci-theme-carbon "$PKG_DIR/luci-theme-carbon" main; then
    echo "::error::luci-theme-carbon 拉取失败"
    exit 1
  fi
  if [ ! -f "$PKG_DIR/luci-theme-carbon/Makefile" ]; then
    echo "::error::$PKG_DIR/luci-theme-carbon/Makefile 不存在，包无法被索引"
    exit 1
  fi
  enable_pkg "luci-theme-carbon"
fi

# ---------------------------------------------------------
# 3. Docker 内核支持（纯内核模块，不含用户态引擎）
# ---------------------------------------------------------
if [ "$DOCKER_KERNEL_ENABLED" = "true" ]; then
  echo "--- Docker 内核支持（仅内核模块与符号）---"
  enable_kernel_sym "DAX"
  enable_kernel_sym "ENCRYPTED_KEYS"

  for kmod in \
      kmod-veth \
      kmod-ipt-nat \
      kmod-ipt-nat6 \
      kmod-ipt-physdev \
      kmod-ipt-extra \
      kmod-nf-ipvs \
      kmod-br-netfilter \
      kmod-nft-compat \
      kmod-dm \
      kmod-fs-ext4 \
      kmod-fs-btrfs \
      kmod-ipvlan \
      kmod-dax \
      kmod-keys-encrypted \
  ; do
      enable_pkg "$kmod"
  done
else
  echo "--- Docker 内核支持未启用 ---"
fi

# ---------------------------------------------------------
# 4. Docker 用户态（包含引擎、客户端、Compose 及 LuCI）
# ---------------------------------------------------------
if [ "$DOCKER_APPS_ENABLED" = "true" ]; then
  echo "--- Docker 用户态软件 ---"
  enable_pkg "containerd"
  enable_pkg "dockerd"
  enable_pkg "docker"
  enable_pkg "docker-compose"
  enable_pkg "luci-app-dockerman"
  enable_pkg "luci-i18n-dockerman-zh-cn"
else
  echo "--- Docker 用户态未启用，强制剔除相关包 ---"
  disable_pkg "containerd"
  disable_pkg "dockerd"
  disable_pkg "docker"
  disable_pkg "docker-compose"
  disable_pkg "luci-app-dockerman"
  disable_pkg "luci-i18n-dockerman-zh-cn"
fi

# ---------------------------------------------------------
# 5. luci-app-traffic（流量统计，依赖 vnstat2）
# ---------------------------------------------------------
if ! clone https://github.com/shb110119/luci-app-traffic "$PKG_DIR/luci-app-traffic" main; then
  echo "::error::luci-app-traffic 拉取失败"
  exit 1
fi
if [ ! -f "$PKG_DIR/luci-app-traffic/Makefile" ]; then
  echo "::error::$PKG_DIR/luci-app-traffic/Makefile 不存在，包无法被索引"
  exit 1
fi
enable_pkg "luci-base"
enable_pkg "vnstat2"
echo "✅ 已启用 luci-app-traffic 及其依赖 (vnstat2)"

# ---------------------------------------------------------
# 6. 包索引重建 + 校验
# ---------------------------------------------------------
if [ -n "$(ls -A "$PKG_DIR" 2>/dev/null)" ]; then
  echo "--- 重建包索引 ---"
  rm -f tmp/.packageinfo tmp/.targetinfo
  rm -f tmp/info/.scan-packageinfo.stamp tmp/info/.scan-targetinfo.stamp
  rm -f tmp/info/.files* 2>/dev/null
  find "$PKG_DIR" -type f -exec touch {} + 2>/dev/null || true

  # ⚠ set -e 下管道失败会立即终止，绕不到下面的 if。用 set +e 包住。
  echo ">>> make prepare-tmpinfo"
  set +e
  make prepare-tmpinfo OPENWRT_BUILD= V=s 2>&1 | tail -30
  RC=${PIPESTATUS[0]}
  set -e
  if [ "$RC" -ne 0 ]; then
    echo "::error::prepare-tmpinfo 失败 (rc=$RC)"
    exit 1
  fi

  if [ "$INSTALL_CARBON" = "true" ] && \
     ! grep -qx "Package: luci-theme-carbon" tmp/.packageinfo 2>/dev/null; then
    echo "::error::luci-theme-carbon 未进 tmp/.packageinfo"
    exit 1
  fi

  if ! grep -qx "Package: luci-app-traffic" tmp/.packageinfo 2>/dev/null; then
    echo "::error::luci-app-traffic 未进 tmp/.packageinfo"
    exit 1
  fi

  echo "✅ 索引校验通过"
else
  echo "package/custom 为空，跳过索引重建"
fi

echo "🎉 diy-part3.sh 执行完毕"
