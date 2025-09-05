#!/bin/bash

###############################################################################
# Harbor HA 环境准备脚本
# 作用: 在所有节点安装必要的软件和配置系统环境
# 使用: bash 01-prepare-env.sh
###############################################################################

set -e

# 颜色输出
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# 日志函数
log_info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

log_step() {
    echo -e "${BLUE}[STEP]${NC} $1"
}

# 检查是否为root用户
check_root() {
    if [[ $EUID -ne 0 ]]; then
        log_error "此脚本需要root权限运行"
        log_info "请使用: sudo bash $0"
        exit 1
    fi
}

# 检测操作系统
detect_os() {
    if [[ -f /etc/redhat-release ]]; then
        OS="centos"
        OS_VERSION=$(cat /etc/redhat-release | grep -oE '[0-9]+' | head -1)
    elif [[ -f /etc/lsb-release ]]; then
        OS="ubuntu"
        OS_VERSION=$(lsb_release -sr | cut -d. -f1)
    else
        log_error "不支持的操作系统"
        exit 1
    fi
    log_info "检测到操作系统: $OS $OS_VERSION"
}

# 配置系统参数
configure_system() {
    log_step "配置系统参数..."
    
    # 关闭防火墙
    if [[ $OS == "centos" ]]; then
        systemctl stop firewalld 2>/dev/null || true
        systemctl disable firewalld 2>/dev/null || true
    elif [[ $OS == "ubuntu" ]]; then
        ufw disable 2>/dev/null || true
    fi
    
    # 关闭SELinux
    if [[ -f /etc/selinux/config ]]; then
        sed -i 's/SELINUX=enforcing/SELINUX=disabled/g' /etc/selinux/config
        setenforce 0 2>/dev/null || true
    fi
    
    # 加载bridge模块（避免bridge相关参数设置失败）
    modprobe br_netfilter 2>/dev/null || true
    
    # 配置内核参数
    cat > /etc/sysctl.d/harbor.conf << EOF
# Harbor HA 系统优化参数
net.ipv4.ip_forward = 1
vm.swappiness = 10
vm.max_map_count = 262144
fs.file-max = 1000000
net.core.somaxconn = 65535
net.ipv4.tcp_max_syn_backlog = 65535
net.core.netdev_max_backlog = 32768
net.ipv4.tcp_tw_reuse = 1
EOF

    # 有条件地添加bridge参数（仅在模块存在时）
    if [[ -f /proc/sys/net/bridge/bridge-nf-call-iptables ]]; then
        echo "net.bridge.bridge-nf-call-iptables = 1" >> /etc/sysctl.d/harbor.conf
    fi
    
    if [[ -f /proc/sys/net/bridge/bridge-nf-call-ip6tables ]]; then
        echo "net.bridge.bridge-nf-call-ip6tables = 1" >> /etc/sysctl.d/harbor.conf
    fi
    
    # 应用系统参数（忽略不存在的参数）
    sysctl -p /etc/sysctl.d/harbor.conf 2>/dev/null || true
    
    # 配置limits
    cat > /etc/security/limits.d/harbor.conf << EOF
* soft nofile 65535
* hard nofile 65535
* soft nproc 65535
* hard nproc 65535
EOF
    
    log_info "系统参数配置完成"
}

# 配置主机名和hosts
configure_hosts() {
    log_step "配置主机名和hosts文件..."
    
    # 获取当前IP
    CURRENT_IP=$(ip route get 8.8.8.8 | grep -oP 'src \K\S+')
    
    # 根据IP设置主机名
    case $CURRENT_IP in
        "192.168.9.131")
            hostnamectl set-hostname harbor-master
            ;;
        "192.168.9.132")
            hostnamectl set-hostname harbor-slave1
            ;;
        "192.168.9.133")
            hostnamectl set-hostname harbor-slave2
            ;;
        *)
            log_warn "未识别的IP地址: $CURRENT_IP"
            ;;
    esac
    
    # 配置hosts文件
    cat >> /etc/hosts << EOF

# Harbor HA Cluster
192.168.9.130 glowan.harbor.com harbor.local harbor-vip
192.168.9.131 harbor-master
192.168.9.132 harbor-slave1
192.168.9.133 harbor-slave2
EOF
    
    log_info "主机名配置完成: $(hostname)"
}

# 清理yum锁
clean_yum_lock() {
    if [[ $OS == "centos" ]]; then
        log_info "检查并清理yum锁..."
        
        # 检查是否有yum进程运行
        if pgrep -f yum >/dev/null; then
            log_warn "发现yum进程正在运行，尝试清理..."
            
            # 强制杀死所有yum进程
            pkill -9 -f yum 2>/dev/null || true
            sleep 2
        fi
        
        # 删除yum锁文件
        rm -f /var/run/yum.pid 2>/dev/null || true
        rm -f /var/lib/rpm/.rpm.lock 2>/dev/null || true
        
        # 清理yum缓存
        yum clean all 2>/dev/null || true
        
        log_info "yum锁清理完成"
    fi
}

# 安装基础软件包
install_basic_packages() {
    log_step "安装基础软件包..."
    
    # 清理yum锁
    clean_yum_lock
    
    if [[ $OS == "centos" ]]; then
        # 备份原有yum源
        mkdir -p /etc/yum.repos.d/backup
        mv /etc/yum.repos.d/*.repo /etc/yum.repos.d/backup/ 2>/dev/null || true
        
        # 使用阿里云官方CentOS源配置
        log_info "配置阿里云CentOS源..."
        curl -o /etc/yum.repos.d/CentOS-Base.repo http://mirrors.aliyun.com/repo/Centos-7.repo
        
        # 跳过EPEL源安装（避免卡顿，Harbor不依赖EPEL）
        log_info "跳过EPEL源安装（Harbor核心功能不需要EPEL包）"
        log_info "如需EPEL包，可稍后手动安装: yum install -y epel-release"

        # 配置yum优化设置
        cat >> /etc/yum.conf << 'EOF'

# Harbor HA 部署优化配置
retries=5
timeout=30
minrate=100
assumeyes=1
keepcache=0
EOF

        # 优化yum性能配置
        log_info "优化yum性能配置..."
        
        # 禁用fastestmirror插件（避免卡顿）
        if [[ -f /etc/yum/pluginconf.d/fastestmirror.conf ]]; then
            sed -i 's/enabled=1/enabled=0/' /etc/yum/pluginconf.d/fastestmirror.conf
            log_info "已禁用fastestmirror插件，提升yum速度"
        fi
        
        # 删除fastestmirror缓存
        rm -f /var/cache/yum/timedhosts.txt 2>/dev/null || true
        rm -f /var/cache/yum/x86_64/7/timedhosts.txt 2>/dev/null || true
        
        # 清理并重建缓存
        log_info "清理yum缓存..."
        yum clean all
        
        log_info "重建yum缓存..."
        yum makecache
        
        # Harbor部署包安装策略说明
        log_info "Harbor部署包安装策略:"
        log_info "  ✅ 安装: Harbor核心依赖包（Docker、工具包等）"
        log_info "  ⚠️  跳过: 大型系统包（kernel等，避免网络超时）"
        log_info "  🎯 目标: 确保Harbor正常部署和运行"
        
        # 跳过系统更新（专注Harbor部署，节省时间）
        log_info "跳过系统更新（专注Harbor部署，节省部署时间）"
        log_info "如需系统更新，可在Harbor部署完成后执行: yum update -y"
        
        # Harbor核心依赖包列表
        # Harbor核心依赖包（仅使用CentOS base源的包）
        harbor_packages=(
            "wget"                           # 文件下载工具
            "curl"                           # HTTP客户端工具  
            "git"                            # 版本控制工具
            "vim"                            # 文本编辑器
            "net-tools"                      # 网络工具(netstat等)
            "telnet"                         # 网络测试工具
            "bash-completion"                # 命令补全
            "yum-utils"                      # yum扩展工具
            "device-mapper-persistent-data"  # Docker存储驱动依赖
            "lvm2"                           # Docker存储管理
            "ntpdate"                        # 时间同步工具
            "tree"                           # 目录树显示
            "rsync"                          # 文件同步工具
        )
        
        # EPEL依赖包（可选，跳过以避免安装问题）
        epel_packages=(
            "nmap-ncat"                      # 网络连接工具
            "htop"                           # 系统监控
            "iotop"                          # IO监控  
            "sshpass"                        # SSH自动密码输入工具
        )
        
        log_info "安装Harbor核心依赖包（仅来自CentOS源）..."
        log_info "包列表: ${harbor_packages[*]}"
        
        # 安装Harbor核心依赖包
        if yum install -y "${harbor_packages[@]}"; then
            log_info "✅ Harbor核心依赖包安装成功"
        else
            log_warn "⚠️  批量安装失败，尝试逐个安装关键包..."
            # 逐个安装关键包
            for package in "${harbor_packages[@]}"; do
                if yum install -y "$package"; then
                    log_info "✅ $package 安装成功"
                else
                    log_warn "❌ $package 安装失败，跳过"
                fi
            done
        fi
        
        log_info "✅ Harbor核心依赖包安装完成"
        log_info "EPEL包（htop、iotop、sshpass等）可稍后手动安装"
                       
    elif [[ $OS == "ubuntu" ]]; then
        # 更新软件源
        apt-get update
        
        # 安装基础包
        apt-get install -y wget curl git vim net-tools telnet netcat \
                          bash-completion apt-transport-https ca-certificates \
                          gnupg lsb-release ntpdate tree htop iotop rsync sshpass
    fi
    
    log_info "基础软件包安装完成"
}

# 同步时间
sync_time() {
    log_step "同步系统时间..."
    
    # 设置时区
    timedatectl set-timezone Asia/Shanghai
    
    # 同步时间
    ntpdate -s pool.ntp.org 2>/dev/null || \
    ntpdate -s ntp.aliyun.com 2>/dev/null || \
    log_warn "时间同步失败，请手动检查"
    
    # 配置chrony (如果可用)
    if command -v chronyd >/dev/null; then
        systemctl enable chronyd
        systemctl start chronyd
    fi
    
    log_info "系统时间: $(date)"
}

# 安装Docker
install_docker() {
    log_step "安装Docker..."
    
    # 检查是否已安装
    if command -v docker >/dev/null; then
        log_info "Docker已安装: $(docker --version)"
        return 0
    fi
    
    if [[ $OS == "centos" ]]; then
        # 添加Docker官方源
        yum-config-manager --add-repo https://download.docker.com/linux/centos/docker-ce.repo
        
        # 安装Docker
        yum install -y docker-ce docker-ce-cli containerd.io
        
    elif [[ $OS == "ubuntu" ]]; then
        # 添加Docker官方GPG密钥
        curl -fsSL https://download.docker.com/linux/ubuntu/gpg | apt-key add -
        
        # 添加Docker官方源
        add-apt-repository "deb [arch=amd64] https://download.docker.com/linux/ubuntu $(lsb_release -cs) stable"
        
        # 安装Docker
        apt-get update
        apt-get install -y docker-ce docker-ce-cli containerd.io
    fi
    
    # 配置Docker
    mkdir -p /etc/docker
    cat > /etc/docker/daemon.json << EOF
{
  "registry-mirrors": [
    "https://docker.mirrors.ustc.edu.cn",
    "https://hub-mirror.c.163.com",
    "https://registry.docker-cn.com"
  ],
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "10m",
    "max-file": "3"
  },
  "storage-driver": "overlay2",
  "exec-opts": ["native.cgroupdriver=systemd"],
  "live-restore": true
}
EOF
    
    # 启动Docker
    systemctl daemon-reload
    systemctl enable docker
    systemctl start docker
    
    # 验证安装
    docker --version
    log_info "Docker安装完成"
}

# 安装Docker Compose
install_docker_compose() {
    log_step "安装Docker Compose..."
    
    # 检查是否已安装
    if command -v docker-compose >/dev/null; then
        log_info "Docker Compose已安装: $(docker-compose --version)"
        return 0
    fi
    
    # 下载并安装Docker Compose
    COMPOSE_VERSION="2.20.2"
    curl -L "https://github.com/docker/compose/releases/download/v${COMPOSE_VERSION}/docker-compose-$(uname -s)-$(uname -m)" \
         -o /usr/local/bin/docker-compose
    
    chmod +x /usr/local/bin/docker-compose
    
    # 创建软链接
    ln -sf /usr/local/bin/docker-compose /usr/bin/docker-compose
    
    # 验证安装
    docker-compose --version
    log_info "Docker Compose安装完成"
}

# 创建工作目录
create_directories() {
    log_step "创建工作目录..."
    
    # 创建Harbor相关目录
    mkdir -p /opt/harbor/{data,logs,certs,config}
    mkdir -p /opt/harbor/data/{registry,database,redis}
    mkdir -p /data/harbor-shared/{registry,database-backup}
    
    # 创建脚本目录
    mkdir -p /opt/scripts
    
    # 设置权限
    chmod -R 755 /opt/harbor
    chmod -R 755 /data/harbor-shared
    
    log_info "工作目录创建完成"
}

# 优化系统性能
optimize_system() {
    log_step "优化系统性能..."
    
    # 禁用不必要的服务
    for service in postfix avahi-daemon cups bluetooth; do
        systemctl disable $service 2>/dev/null || true
        systemctl stop $service 2>/dev/null || true
    done
    
    # 优化内存设置
    echo 'vm.dirty_ratio = 15' >> /etc/sysctl.d/harbor.conf
    echo 'vm.dirty_background_ratio = 5' >> /etc/sysctl.d/harbor.conf
    
    # 优化网络设置
    echo 'net.ipv4.tcp_keepalive_time = 600' >> /etc/sysctl.d/harbor.conf
    echo 'net.ipv4.tcp_keepalive_intvl = 60' >> /etc/sysctl.d/harbor.conf
    echo 'net.ipv4.tcp_keepalive_probes = 3' >> /etc/sysctl.d/harbor.conf
    
    # 应用系统参数（忽略不存在的参数错误）
    sysctl -p /etc/sysctl.d/harbor.conf 2>/dev/null || true
    
    log_info "系统优化完成"
}

# 安装监控工具
install_monitoring_tools() {
    log_step "安装监控工具..."
    
    if [[ $OS == "centos" ]]; then
        yum install -y sysstat iftop nethogs
    elif [[ $OS == "ubuntu" ]]; then
        apt-get install -y sysstat iftop nethogs
    fi
    
    log_info "监控工具安装完成"
}

# 主函数
main() {
    log_info "=========================================="
    log_info "Harbor HA 环境准备脚本"
    log_info "=========================================="
    
    check_root
    detect_os
    configure_system
    configure_hosts
    install_basic_packages
    sync_time
    install_docker
    install_docker_compose
    create_directories
    optimize_system
    install_monitoring_tools
    
    log_info "=========================================="
    log_info "环境准备完成！"
    log_info "主机名: $(hostname)"
    log_info "IP地址: $(ip route get 8.8.8.8 | grep -oP 'src \K\S+')"
    log_info "Docker: $(docker --version)"
    log_info "Docker Compose: $(docker-compose --version)"
    log_info "=========================================="
    log_info "下一步: 运行 02-setup-ssh.sh 配置SSH"
    log_info "=========================================="
}

# 执行主函数
main "$@"

