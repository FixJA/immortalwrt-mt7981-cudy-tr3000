#!/usr/bin/env bash
#
# build-local.sh - 本地编译 ImmortalWrt Cudy TR3000 (256M) 固件
#
# 移植自 .github/workflows/openwrt-builder.yml 的 build job,
# 适用于本地 `toolbox enter openwrt` (Ubuntu) 环境。
#
# 用法:
#   toolbox enter openwrt
#   cd <项目根目录>
#   ./build-local.sh
#
# 可选环境变量:
#   REPO_COMMIT=<hash>   指定源码 commit 编译，留空则拉取分支最新
#   SKIP_APT=1           跳过依赖安装步骤
#   SKIP_FETCH=1         跳过 feeds update/install (已执行过时使用)
#

set -eo pipefail

# ============================================================
# 配置变量
# ============================================================
WORKSPACE="$(cd "$(dirname "$0")" && pwd)"   # 项目根目录 (替代 CI 的 $GITHUB_WORKSPACE)
SRC_DIR="$WORKSPACE/openwrt"                  # 源码克隆位置 (项目目录下)
CONFIG_FILE="$WORKSPACE/config/256m.config"   # 固定使用 256M 配置
CCACHE_DIR="$WORKSPACE/.ccache"               # ccache 缓存放项目内, 便于复用
CCACHE_MAXSIZE="2G"
REPO_URL="https://github.com/padavanonly/immortalwrt-mt798x-6.6"
REPO_BRANCH="openwrt-24.10-6.6"
FEEDS_CONF="feeds.conf.default"
DIY_P1_SH="diy-part1.sh"
DIY_P2_SH="diy-part2.sh"
TZ="Asia/Shanghai"

# 让 diy 脚本里的 $GITHUB_WORKSPACE 指向本地项目根目录
export GITHUB_WORKSPACE="$WORKSPACE"
export TZ

# 日志辅助
log()  { echo -e "\033[1;34m[build-local]\033[0m $*"; }
err()  { echo -e "\033[1;31m[ERROR]\033[0m $*" >&2; }
die()  { err "$*"; exit 1; }

cd "$WORKSPACE"

# ============================================================
# 1. 安装编译依赖 (apt, 幂等)
# ============================================================
install_deps() {
    log "🛠️  安装编译依赖 (apt)..."
    sudo -E apt-get -qq update
    sudo -E apt-get -qq install -y \
        ack antlr3 asciidoc autoconf automake autopoint binutils bison build-essential \
        bzip2 ccache clang cmake cpio curl device-tree-compiler ecj fastjar flex gawk gettext \
        gcc-multilib g++-multilib git gnutls-dev gperf haveged help2man intltool lib32gcc-s1 \
        libc6-dev-i386 libelf-dev libglib2.0-dev libgmp3-dev libltdl-dev libmpc-dev libmpfr-dev \
        libncurses-dev libpython3-dev libreadline-dev libssl-dev libtool libyaml-dev libz-dev \
        lld llvm lrzsz mkisofs msmtp nano ninja-build p7zip p7zip-full patch pkgconf python3 \
        python3-pip python3-ply python3-docutils python3-pyelftools qemu-utils re2c rsync scons \
        squashfs-tools subversion swig texinfo uglifyjs upx-ucl unzip vim wget xmlto xxd \
        zlib1g-dev zstd
}

if [ "${SKIP_APT:-0}" != "1" ]; then
    # 检查关键工具是否齐全, 缺失则安装
    if ! command -v ccache >/dev/null 2>&1 || ! command -v device-tree-compiler >/dev/null 2>&1; then
        install_deps
    else
        log "✅ 依赖已安装, 跳过 (用 SKIP_APT=0 强制安装)"
    fi
else
    log "⏭️  SKIP_APT=1, 跳过依赖安装"
fi

# ============================================================
# 2. 克隆源码 (若已存在则跳过)
# ============================================================
if [ ! -d "$SRC_DIR/.git" ]; then
    log "🪜  克隆源码 $REPO_URL (分支 $REPO_BRANCH)..."
    git clone "$REPO_URL" -b "$REPO_BRANCH" --single-branch --filter=blob:none "$SRC_DIR"
fi

if [ -n "${REPO_COMMIT:-}" ]; then
    log "📌 检出到指定 commit: $REPO_COMMIT"
    git -C "$SRC_DIR" checkout "$REPO_COMMIT"
fi

# ============================================================
# 3. 配置 ccache
# ============================================================
log "🔧 配置 ccache (max_size=$CCACHE_MAXSIZE, dir=$CCACHE_DIR)..."
mkdir -p "$CCACHE_DIR"
ccache --set-config=max_size="$CCACHE_MAXSIZE"
ccache --set-config=cache_dir="$CCACHE_DIR"
ccache --set-config=compression=true
ccache -z
export CCACHE_DIR

# ============================================================
# 4. 更新 & 安装 feeds + DIY 脚本
#    (完全复刻 CI 的 "Update & Install feeds" 步骤)
# ============================================================
if [ "${SKIP_FETCH:-0}" != "1" ]; then
    log "🧬 更新 & 安装 feeds..."
    cd "$SRC_DIR"

    # 若存在自定义 feeds.conf.default 则启用
    if [ -e "$WORKSPACE/$FEEDS_CONF" ]; then
        mv "$WORKSPACE/$FEEDS_CONF" feeds.conf.default
    fi

    # DIY part1: feeds update 之前 (克隆第三方包 + 本地 meta 包)
    chmod +x "$WORKSPACE/$DIY_P1_SH"
    "$WORKSPACE/$DIY_P1_SH"

    ./scripts/feeds update -a
    ./scripts/feeds install -a

    # DIY part2: feeds install 之后 (patch rust / 文件名加日期)
    chmod +x "$WORKSPACE/$DIY_P2_SH"
    "$WORKSPACE/$DIY_P2_SH"
else
    log "⏭️  SKIP_FETCH=1, 跳过 feeds 步骤"
fi

# ============================================================
# 5. 编译 256M 固件
# ============================================================
log "🚀 开始编译 256M 固件 (config/256m.config)..."
cd "$SRC_DIR"

# 加载配置并展开
cp -f "$CONFIG_FILE" "$SRC_DIR/.config"

# 修正 CONFIG_CCACHE_DIR: CI 配置里硬编码了 /workdir/.ccache (本地不存在),
# 改为项目内的 $CCACHE_DIR, 避免 "Failed to create directory ... Permission denied"
sed -i "s|^CONFIG_CCACHE_DIR=.*|CONFIG_CCACHE_DIR=\"$CCACHE_DIR\"|" "$SRC_DIR/.config"

make defconfig

# 下载源码包
make download -j"$(nproc)"

# 多线程编译 (ccache 加速), 失败则单线程 verbose 重试
if ! make -j"$(nproc)" CC="ccache gcc" CXX="ccache g++"; then
    log "⚠️  多线程编译失败, 单线程重试 (V=s)..."
    make -j1 V=s
fi

log "✅ 编译完成"
df -hT "$SRC_DIR"

# ============================================================
# 6. 收集产物
# ============================================================
log "📥 收集 sysupgrade 固件到 firmware_collection/..."
mkdir -p "$WORKSPACE/firmware_collection"
find "$SRC_DIR/bin/targets/" -name "*sysupgrade.bin" -exec cp {} "$WORKSPACE/firmware_collection/" \;

log "📦 产物列表:"
ls -lh "$WORKSPACE/firmware_collection/"

log "🎉 全部完成!"
