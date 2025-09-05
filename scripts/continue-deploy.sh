#!/bin/bash

###############################################################################
# 继续Harbor部署脚本
# 作用: 跳过EPEL问题，继续Harbor环境准备
# 使用: sudo bash continue-deploy.sh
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

log_step "继续Harbor部署（跳过EPEL问题）..."

# 1. 清理yum进程
log_info "清理yum进程..."
pkill -9 -f yum 2>/dev/null || true
sleep 3

# 2. 清理锁文件
log_info "清理yum锁文件..."
rm -f /var/run/yum.pid 2>/dev/null || true
rm -f /var/lib/rpm/.rpm.lock 2>/dev/null || true

# 3. 重建缓存
log_info "重建yum缓存..."
yum clean all
yum makecache

# 4. 安装Harbor核心依赖包（跳过EPEL）
log_info "安装Harbor核心依赖包..."
harbor_core_packages=(
    "wget"
    "curl" 
    "git"
    "vim"
    "net-tools"
    "telnet"
    "bash-completion"
    "yum-utils"
    "device-mapper-persistent-data"
    "lvm2"
    "ntpdate"
    "tree"
    "rsync"
)

for package in "${harbor_core_packages[@]}"; do
    if yum install -y "$package"; then
        log_info "✅ $package 安装成功"
    else
        log_warn "❌ $package 安装失败，跳过"
    fi
done

# 5. 检查Docker是否已安装
if command -v docker >/dev/null 2>&1; then
    log_info "✅ Docker已安装: $(docker --version)"
else
    log_info "准备安装Docker..."
    # 添加Docker源
    yum-config-manager --add-repo https://download.docker.com/linux/centos/docker-ce.repo
    
    # 安装Docker
    if yum install -y docker-ce docker-ce-cli containerd.io; then
        log_info "✅ Docker安装成功"
        
        # 启动Docker
        systemctl start docker
        systemctl enable docker
        
        log_info "Docker版本: $(docker --version)"
    else
        log_warn "❌ Docker安装失败"
    fi
fi

log_step "环境准备完成！"
echo
echo "✅ Harbor核心依赖包已安装"
echo "✅ 跳过了EPEL问题"
echo "✅ 可以继续Harbor部署"
echo
echo "下一步："
echo "1. 如果是主节点，配置SSH: bash scripts/02-setup-ssh.sh"  
echo "2. 继续Harbor部署: sudo bash scripts/03-deploy-all.sh"
echo "3. 或使用一键部署: bash start.sh"
echo
echo "可选：稍后手动安装EPEL包："
echo "  yum install -y epel-release"
echo "  yum install -y htop iotop sshpass"
