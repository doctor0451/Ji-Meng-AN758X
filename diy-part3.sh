#!/bin/bash
# ================================================================
# diy-part3.sh —— 扩展插件 / 主题 / Docker 注入
# 运行目录: ponwrt 源码根（feeds 装完、diy-part1/2 之间、defconfig 之前）
# 由 My-Build-PonWrt.yml / My-Build-PonWrt-all.yml 的
#   "Apply customizations (diy-part3.sh)" 步骤调用
#
# 环境变量（由 workflow 注入，均可缺省）：
#   INSTALL_PLUGINS        true/false  安装 plugin.txt 中列出的插件
#   INSTALL_CARBON         true/false  注入 luci-theme-carbon 主题
#   DOCKER_KERNEL_ENABLED  true/false  启用 Docker 内核支持（kmod 符号）
#   DOCKER_APPS_ENABLED    true/false  启用 Docker 用户态软件
#   PROFILE                机型 profile（用于按机型收口）
# ================================================================

set -uo pipefail

echo "=========================================="
echo "扩展定制 (diy-part3.sh)"
echo "=========================================="

INSTALL_PLUGINS="${INSTALL_PLUGINS:-true}"
INSTALL_CARBON="${INSTALL_CARBON:-true}"
DOCKER_KERNEL_ENABLED="${DOCKER_KERNEL_ENABLED:-true}"
DOCKER_APPS_ENABLED="${DOCKER_APPS_ENABLED:-false}"
PROFILE="${PROFILE:-unknown}"

REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
PKG_DIR="package/custom"
mkdir -p "$PKG_DIR"

echo "配置：INSTALL_PLUGINS=$INSTALL_PLUGINS CARBON=$INSTALL_CARBON DOCKER_KERNEL=$DOCKER_KERNEL_ENABLED DOCKER_APPS=$DOCKER_APPS_ENABLED PROFILE=$PROFILE"

cfg_enable() {
  local sym="$1"
  [ -f .config ] || return 0
  sed -i "/^${sym}=/d; /^# ${sym} is not set/d" .config
  echo "${sym}=y" >> .config
}

# ---------------------------------------------------------
# 1. plugin.txt（保留原有分类解析逻辑，不改文件结构）
# ---------------------------------------------------------
if [ "$INSTALL_PLUGINS" = "true" ]; then
  PLUGIN_FILE="$REPO_DIR/plugin.txt"
  if [ -f "$PLUGIN_FILE" ]; then
    echo "--- 读取 plugin.txt（$PLUGIN_FILE）---"
    current_section=""
    while IFS= read -r line || [ -n "$line" ]; do
      line="${line%%#*}"
      line="$(printf '%s' "$line" | tr -d '[:space:]')"
      [ -n "$line" ] || continue
      case "$line" in
        *：*|*:)
          case "$line" in
            *luci*|*LuCI*) current_section="luci" ;;
            *主题*|*theme*) current_section="theme" ;;
            *) current_section="plugin" ;;
          esac
          echo "  [分类] $line"
          continue
          ;;
      esac
      sym=""
      case "$current_section" in
        luci)
          case "$line" in
            luci-app-*|luci-theme-*|luci-i18n-*) sym="$line" ;;
            *) sym="luci-app-${line}" ;;
          esac
          ;;
        theme)
          case "$line" in
            luci-theme-*) sym="$line" ;;
            *) sym="luci-theme-${line}" ;;
          esac
          ;;
        *)
          case "$line" in
            CONFIG_PACKAGE_*) sym="$line" ;;
            *) sym="CONFIG_PACKAGE_${line}" ;;
          esac
          ;;
      esac
      case "$sym" in
        CONFIG_PACKAGE_*) ;;
        *) sym="CONFIG_PACKAGE_${sym}" ;;
      esac
      cfg_enable "$sym"
      echo "  ✅ 启用 $sym"
    done < "$PLUGIN_FILE"
  else
    echo "::warning::未找到 $PLUGIN_FILE，跳过 plugin.txt 插件注入"
  fi
else
  echo "INSTALL_PLUGINS=false，跳过 plugin.txt"
fi

# ---------------------------------------------------------
# 2. luci-theme-carbon（mrjoechen/luci-theme-carbon）
# ---------------------------------------------------------
if [ "$INSTALL_CARBON" = "true" ]; then
  CARBON_DIR="$PKG_DIR/luci-theme-carbon"
  if [ -d "$CARBON_DIR" ] && [ -f "$CARBON_DIR/Makefile" ]; then
    echo "已存在，跳过: $CARBON_DIR"
  else
    echo "--- 拉取 luci-theme-carbon（mrjoechen/luci-theme-carbon）---"
    TMP="$(mktemp -d)/carbon"
    if git clone --depth 1 https://github.com/mrjoechen/luci-theme-carbon "$TMP" 2>&1 | tail -3; then
      if [ -f "$TMP/Makefile" ]; then
        rm -rf "$CARBON_DIR"; cp -a "$TMP" "$CARBON_DIR"
      elif [ -f "$TMP/luci-theme-carbon/Makefile" ]; then
        rm -rf "$CARBON_DIR"; cp -a "$TMP/luci-theme-carbon" "$CARBON_DIR"
      else
        echo "::warning::luci-theme-carbon 仓库结构异常（找不到 Makefile），跳过"
      fi
      rm -rf "$TMP"
    else
      echo "::warning::luci-theme-carbon 拉取失败，跳过主题注入"
      rm -rf "$TMP"
    fi
  fi
  if [ -d "$CARBON_DIR" ] && [ -f "$CARBON_DIR/Makefile" ]; then
    cfg_enable "CONFIG_PACKAGE_luci-theme-carbon"
    echo "✅ 已启用 luci-theme-carbon"
  fi
else
  echo "INSTALL_CARBON=false，跳过 carbon 主题"
fi

# ---------------------------------------------------------
# 3. Docker 内核支持 —— 必须编进固件的 kmod 全部在此
#    dockerd Makefile 依赖（OpenWrt packages feed）：
#      +kmod-br-netfilter +kmod-ikconfig +kmod-nf-conntrack-netlink
#      +kmod-nf-ipvs +kmod-nf-nat +kmod-veth
#    另外 dockerd 运行时还常需：kmod-ipt-nat / kmod-ipt-raw / kmod-nf-conntrack
#    ⚠ 自编固件 vermagic 与官方源不一致，kmod 无法后装，必须编译时集成
# ---------------------------------------------------------
if [ "$DOCKER_KERNEL_ENABLED" = "true" ]; then
  echo "--- 启用 Docker 内核支持（全部 kmod 编进固件）---"
  KERNEL_FIX="
CONFIG_CGROUPS=y
CONFIG_CGROUP_NS=y
CONFIG_NAMESPACES=y
CONFIG_NET_NS=y
CONFIG_PID_NS=y
CONFIG_IPC_NS=y
CONFIG_UTS_NS=y
CONFIG_USER_NS=y
CONFIG_CGROUP_FREEZER=y
CONFIG_CGROUP_DEVICE=y
CONFIG_CGROUP_CPUACCT=y
CONFIG_CGROUP_PIDS=y
CONFIG_MEMCG=y
CONFIG_OVERLAY_FS=y
CONFIG_VETH=y
CONFIG_BRIDGE=y
CONFIG_BRIDGE_NETFILTER=y
CONFIG_NETFILTER_XT_MATCH_ADDRTYPE=y
CONFIG_NETFILTER_XT_MATCH_IPVS=y
CONFIG_IP_NF_NAT=y
CONFIG_IP_NF_TARGET_MASQUERADE=y
CONFIG_NETFILTER_XT_MARK=y
CONFIG_NETFILTER_XT_MATCH_CONNTRACK=y
CONFIG_POSIX_MQUEUE=y
CONFIG_DEVPTS_MULTIPLE_INSTANCES=y
"
  for kconf in target/linux/airoha/*/config-6.*; do
    [ -f "$kconf" ] || continue
    while IFS= read -r kline; do
      [ -n "$kline" ] || continue
      ksym=$(printf '%s' "$kline" | sed -E 's/^CONFIG_([A-Za-z0-9_]+)=.*/\1/')
      if grep -qE "^(# )?CONFIG_${ksym}([= ]|$)" "$kconf"; then
        continue
      fi
      printf '%s\n' "$kline" >> "$kconf"
      echo "  ✅ $kconf 补 $ksym"
    done <<< "$KERNEL_FIX"
  done

  # dockerd Makefile 声明的全部 kmod + 常见运行时 kmod
  for p in \
    kmod-br-netfilter \
    kmod-ikconfig \
    kmod-nf-conntrack-netlink \
    kmod-nf-ipvs \
    kmod-nf-nat \
    kmod-veth \
    kmod-ipt-nat \
    kmod-ipt-raw \
    kmod-nf-conntrack \
    kmod-nf-nathelper \
    kmod-ipt-conntrack \
    kmod-ipt-core \
    kmod-ipt-nat6 \
    kmod-nft-compat \
    kmod-docker ; do
    cfg_enable "CONFIG_PACKAGE_${p}"
  done
  echo "✅ Docker 内核 kmod 符号已写入（不存在的会被 defconfig 剔除，但 dockerd 依赖的已在列表中）"
else
  echo "DOCKER_KERNEL_ENABLED=false，跳过 Docker 内核支持"
fi

# ---------------------------------------------------------
# 4. Docker 用户态软件 —— 含 docker CLI 和 docker-compose
#    docker-compose 依赖 docker CLI；dockerd 依赖 containerd/runc/tini
# ---------------------------------------------------------
if [ "$DOCKER_APPS_ENABLED" = "true" ]; then
  echo "--- 启用 Docker 用户态软件（含 docker CLI + docker-compose）---"
  for p in \
    dockerd \
    docker \
    containerd \
    runc \
    tini \
    docker-compose \
    luci-app-dockerman ; do
    cfg_enable "CONFIG_PACKAGE_${p}"
  done
  echo "✅ Docker 用户态包符号已写入（docker CLI + docker-compose + dockerd 全家桶）"
else
  echo "DOCKER_APPS_ENABLED=false，跳过 Docker 用户态软件"
  echo "::warning::docker_apps=false 时不会编入 docker CLI 和 docker-compose；"
  echo "::warning::刷机后 apk add docker-compose 会因缺 docker CLI 或 kmod 而无法正常工作。"
  echo "::warning::要满足「刷机后直接装 docker-compose 就能用」，请设 docker_apps=true。"
fi

echo "🎉 diy-part3.sh 执行完毕"
