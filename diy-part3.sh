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
#
# 约定：
#   - 所有改动只写 .config 与 package/custom，不 touch 源码树其它位置
#   - 全部幂等：重复执行不会重复追加
#   - 缺少 plugin.txt / 主题仓库时只 warning，不阻断构建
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

# 本 CI 仓库根目录（脚本随 checkout 一起下来）
REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
PKG_DIR="package/custom"
mkdir -p "$PKG_DIR"

echo "配置：INSTALL_PLUGINS=$INSTALL_PLUGINS CARBON=$INSTALL_CARBON DOCKER_KERNEL=$DOCKER_KERNEL_ENABLED DOCKER_APPS=$DOCKER_APPS_ENABLED PROFILE=$PROFILE"

# ---------------------------------------------------------
# 工具函数：向 .config 幂等追加 "CONFIG_X=y"
# ---------------------------------------------------------
cfg_enable() {
  local sym="$1"
  [ -f .config ] || return 0
  # 删掉已有的 =y / =m / is not set 行，再追加
  sed -i "/^${sym}=/d; /^# ${sym} is not set/d" .config
  echo "${sym}=y" >> .config
}

cfg_disable() {
  local sym="$1"
  [ -f .config ] || return 0
  sed -i "/^${sym}=/d; /^# ${sym} is not set/d" .config
  echo "# ${sym} is not set" >> .config
}

# ---------------------------------------------------------
# 1. plugin.txt 插件清单
#    格式：每行一个包名（CONFIG_PACKAGE_<名>=y），# 开头为注释
#    文件位置：仓库根 plugin.txt（可选）
# ---------------------------------------------------------
if [ "$INSTALL_PLUGINS" = "true" ]; then
  PLUGIN_FILE="$REPO_DIR/plugin.txt"
  if [ -f "$PLUGIN_FILE" ]; then
    echo "--- 读取 plugin.txt（$PLUGIN_FILE）---"
    while IFS= read -r line || [ -n "$line" ]; do
      # 去掉行尾注释与空白
      line="${line%%#*}"
      line="$(printf '%s' "$line" | tr -d '[:space:]')"
      [ -n "$line" ] || continue
      # 允许直接写 CONFIG_PACKAGE_xxx 或裸包名
      case "$line" in
        CONFIG_PACKAGE_*) sym="$line" ;;
        *)                 sym="CONFIG_PACKAGE_${line}" ;;
      esac
      cfg_enable "$sym"
      echo "  ✅ 启用 $sym"
    done < "$PLUGIN_FILE"
  else
    echo "::warning::未找到 $PLUGIN_FILE，跳过 plugin.txt 插件注入（请确认仓库根存在 plugin.txt）"
  fi
else
  echo "INSTALL_PLUGINS=false，跳过 plugin.txt"
fi

# ---------------------------------------------------------
# 2. luci-theme-carbon 主题
#    源：mrjoechen/luci-theme-carbon（若不存在则 warning）
# ---------------------------------------------------------
if [ "$INSTALL_CARBON" = "true" ]; then
  CARBON_DIR="$PKG_DIR/luci-theme-carbon"
  if [ -d "$CARBON_DIR" ] && [ -f "$CARBON_DIR/Makefile" ]; then
    echo "已存在，跳过: $CARBON_DIR"
  else
    echo "--- 拉取 luci-theme-carbon（mrjoechen/luci-theme-carbon）---"
    TMP="$(mktemp -d)/carbon"
    if git clone --depth 1 https://github.com/mrjoechen/luci-theme-carbon "$TMP" 2>&1 | tail -3; then
      # 仓库可能是 monorepo，包在子目录；探测
      if [ -f "$TMP/Makefile" ]; then
        rm -rf "$CARBON_DIR"
        cp -a "$TMP" "$CARBON_DIR"
      elif [ -f "$TMP/luci-theme-carbon/Makefile" ]; then
        rm -rf "$CARBON_DIR"
        cp -a "$TMP/luci-theme-carbon" "$CARBON_DIR"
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
# 3. Docker 内核支持
#    通过内核符号与 kmod 包启用容器所需特性。
#    注意：这些符号是否被 Kconfig 接受取决于内核版本/target；
#    不被接受时 defconfig 会剔除，属正常，不阻断构建。
# ---------------------------------------------------------
if [ "$DOCKER_KERNEL_ENABLED" = "true" ]; then
  echo "--- 启用 Docker 内核支持 ---"
  # 内核配置：写入 target 的 config-6.x（不是 .config，CONFIG_KERNEL_* 无效）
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

  # 包符号（kmod 与 docker 本体）—— 存在才启用，不存在 defconfig 会剔除
  for p in \
    kmod-docker \
    kmod-veth \
    kmod-br-netfilter \
    kmod-nf-nat \
    kmod-nf-conntrack \
    kmod-ipt-nat \
    dockerd \
    docker \
    containerd \
    runc \
    tini \
    docker-compose ; do
    cfg_enable "CONFIG_PACKAGE_${p}"
  done
  echo "✅ Docker 内核/包符号已写入（不存在的会被 defconfig 剔除）"
else
  echo "DOCKER_KERNEL_ENABLED=false，跳过 Docker 内核支持"
fi

# ---------------------------------------------------------
# 4. Docker 用户态软件
# ---------------------------------------------------------
if [ "$DOCKER_APPS_ENABLED" = "true" ]; then
  echo "--- 启用 Docker 用户态软件 ---"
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
  echo "✅ Docker 用户态包符号已写入"
else
  echo "DOCKER_APPS_ENABLED=false，跳过 Docker 用户态软件"
fi

echo "🎉 diy-part3.sh 执行完毕"
