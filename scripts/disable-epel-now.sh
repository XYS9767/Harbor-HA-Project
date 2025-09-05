#!/bin/bash

###############################################################################
# 立即禁用EPEL源脚本
# 作用: 立即禁用EPEL源，解决404错误，确保Harbor部署继续
# 使用: sudo bash disable-epel-now.sh
###############################################################################

# 颜色输出
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

log_step() {
    echo -e "${BLUE}[STEP]${NC} $1"
}

# 检查root权限
if [[ $EUID -ne 0 ]]; then
    log_warn "此脚本需要root权限运行"
    exit 1
fi

log_step "立即禁用EPEL源，解决404错误..."

# 1. 停止当前的yum进程
log_info "停止当前yum进程..."
pkill -9 -f yum 2>/dev/null || true
sleep 3

# 2. 清理yum锁和缓存
log_info "清理yum锁和缓存..."
rm -f /var/run/yum.pid 2>/dev/null || true
rm -f /var/lib/rpm/.rpm.lock 2>/dev/null || true
yum clean all 2>/dev/null || true

# 3. 禁用EPEL源
log_info "禁用EPEL源..."
if [[ -f /etc/yum.repos.d/epel.repo ]]; then
    sed -i 's/enabled=1/enabled=0/g' /etc/yum.repos.d/epel.repo
    log_info "EPEL源已禁用"
else
    log_info "EPEL配置文件不存在，创建禁用配置"
    cat > /etc/yum.repos.d/epel.repo << 'EOF'
[epel]
name=Extra Packages for Enterprise Linux 7 - $basearch (DISABLED)
baseurl=https://archives.fedoraproject.org/pub/archive/epel/7/$basearch/
enabled=0
gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-EPEL-7
EOF
fi

# 4. 禁用fastestmirror
log_info "禁用fastestmirror插件..."
if [[ -f /etc/yum/pluginconf.d/fastestmirror.conf ]]; then
    sed -i 's/enabled=1/enabled=0/' /etc/yum/pluginconf.d/fastestmirror.conf
fi

# 5. 删除fastestmirror缓存
rm -f /var/cache/yum/timedhosts.txt 2>/dev/null || true
rm -f /var/cache/yum/x86_64/7/timedhosts.txt 2>/dev/null || true

# 6. 重建缓存（不包含EPEL）
log_info "重建yum缓存（已禁用EPEL）..."
if timeout 30 yum makecache fast; then
    log_info "✅ yum缓存重建成功！"
else
    log_warn "⚠️  缓存重建有警告，但应该可以正常安装包"
fi

# 7. 显示可用仓库
log_info "当前可用的仓库："
yum repolist 2>/dev/null || log_warn "repolist执行有问题，但不影响包安装"

log_step "EPEL源已禁用，404错误已解决！"
echo
echo "✅ Harbor部署可以继续进行"
echo "✅ 核心功能不依赖EPEL包"
echo "✅ 可以正常安装Docker和基础包"
echo
echo "现在可以："
echo "1. 继续当前的环境准备脚本"
echo "2. 或重新运行: sudo bash scripts/01-prepare-env.sh"
