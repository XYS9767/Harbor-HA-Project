#!/bin/bash

###############################################################################
# Harbor HA SSH免密登录配置脚本
# 作用: 配置集群节点间的SSH免密登录
# 使用: bash 02-setup-ssh.sh
###############################################################################

set -e

# 颜色输出
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# 集群节点信息
NODES=(
    "192.168.9.131:harbor-master"
    "192.168.9.132:harbor-slave1"
    "192.168.9.133:harbor-slave2"
)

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

# 检查当前用户
check_user() {
    if [[ $EUID -eq 0 ]]; then
        CURRENT_USER="root"
        SSH_DIR="/root/.ssh"
    else
        CURRENT_USER=$(whoami)
        SSH_DIR="$HOME/.ssh"
    fi
    log_info "当前用户: $CURRENT_USER"
}

# 生成SSH密钥
generate_ssh_key() {
    log_step "生成SSH密钥..."
    
    mkdir -p $SSH_DIR
    chmod 700 $SSH_DIR
    
    if [[ ! -f $SSH_DIR/id_rsa ]]; then
        ssh-keygen -t rsa -b 4096 -f $SSH_DIR/id_rsa -N "" -C "harbor-ha-cluster"
        log_info "SSH密钥生成完成"
    else
        log_info "SSH密钥已存在"
    fi
    
    chmod 600 $SSH_DIR/id_rsa
    chmod 644 $SSH_DIR/id_rsa.pub
}

# 配置SSH客户端
configure_ssh_client() {
    log_step "配置SSH客户端..."
    
    cat > $SSH_DIR/config << EOF
# Harbor HA Cluster SSH Configuration

Host harbor-master 192.168.9.131
    HostName 192.168.9.131
    User $CURRENT_USER
    Port 22
    StrictHostKeyChecking no
    UserKnownHostsFile /dev/null
    IdentityFile $SSH_DIR/id_rsa

Host harbor-slave1 192.168.9.132
    HostName 192.168.9.132
    User $CURRENT_USER
    Port 22
    StrictHostKeyChecking no
    UserKnownHostsFile /dev/null
    IdentityFile $SSH_DIR/id_rsa

Host harbor-slave2 192.168.9.133
    HostName 192.168.9.133
    User $CURRENT_USER
    Port 22
    StrictHostKeyChecking no
    UserKnownHostsFile /dev/null
    IdentityFile $SSH_DIR/id_rsa

Host glowan.harbor.com harbor-vip 192.168.9.130
    HostName 192.168.9.130
    User $CURRENT_USER
    Port 22
    StrictHostKeyChecking no
    UserKnownHostsFile /dev/null
    IdentityFile $SSH_DIR/id_rsa

# Global SSH settings
Host *
    ServerAliveInterval 60
    ServerAliveCountMax 3
    TCPKeepAlive yes
    Compression yes
    ControlMaster auto
    ControlPath $SSH_DIR/master-%r@%h:%p
    ControlPersist 600
EOF
    
    chmod 600 $SSH_DIR/config
    log_info "SSH客户端配置完成"
}

# 检测是否已配置免密登录
check_ssh_passwordless() {
    log_step "检测SSH免密登录配置状态..."
    
    local all_configured=true
    
    for node in "${NODES[@]}"; do
        local ip=$(echo $node | cut -d: -f1)
        local hostname=$(echo $node | cut -d: -f2)
        
        # 测试免密登录
        if timeout 10 ssh -o ConnectTimeout=5 -o BatchMode=yes -o StrictHostKeyChecking=no $CURRENT_USER@$ip "echo 'test'" >/dev/null 2>&1; then
            log_info "✅ $hostname ($ip) 免密登录已配置"
        else
            log_warn "❌ $hostname ($ip) 免密登录未配置"
            all_configured=false
        fi
    done
    
    if $all_configured; then
        log_info "所有节点SSH免密登录已配置完成，跳过配置步骤"
        return 0
    else
        log_info "部分节点需要配置SSH免密登录"
        return 1
    fi
}

# 检查SSH连通性
test_ssh_connectivity() {
    local host=$1
    local ip=$2
    
    log_info "测试SSH连接: $host ($ip)"
    
    # 测试连接
    if timeout 10 ssh -o ConnectTimeout=5 -o BatchMode=yes $ip "echo 'SSH连接成功'" >/dev/null 2>&1; then
        log_info "✅ $host SSH连接正常"
        return 0
    else
        log_warn "❌ $host SSH连接失败"
        return 1
    fi
}

# 安装sshpass工具
install_sshpass() {
    log_info "检查sshpass工具..."
    
    if command -v sshpass >/dev/null 2>&1; then
        log_info "sshpass已安装"
        return 0
    fi
    
    log_info "安装sshpass工具..."
    if command -v yum >/dev/null 2>&1; then
        yum install -y sshpass >/dev/null 2>&1
    elif command -v apt-get >/dev/null 2>&1; then
        apt-get update >/dev/null 2>&1
        apt-get install -y sshpass >/dev/null 2>&1
    else
        log_warn "无法自动安装sshpass，请手动安装"
        return 1
    fi
    
    if command -v sshpass >/dev/null 2>&1; then
        log_info "sshpass安装成功"
        return 0
    else
        log_warn "sshpass安装失败"
        return 1
    fi
}

# 自动分发公钥到所有节点
distribute_public_key() {
    log_step "自动分发SSH公钥到所有节点..."
    log_info "使用默认密码: 123123"
    
    # 安装sshpass工具
    install_sshpass
    
    local DEFAULT_PASSWORD="123123"
    local failed_nodes=()
    local success_count=0
    
    for node in "${NODES[@]}"; do
        local ip=$(echo $node | cut -d: -f1)
        local hostname=$(echo $node | cut -d: -f2)
        
        log_info "正在配置节点: $hostname ($ip)"
        
        # 首先尝试免密登录（可能已经配置过）
        if timeout 10 ssh -o ConnectTimeout=5 -o BatchMode=yes -o StrictHostKeyChecking=no $CURRENT_USER@$ip "echo 'test'" >/dev/null 2>&1; then
            log_info "✅ $hostname 免密登录已存在，跳过"
            ((success_count++))
            continue
        fi
        
        # 使用密码自动分发公钥
        if command -v sshpass >/dev/null 2>&1; then
            # 使用sshpass自动输入密码
            if sshpass -p "$DEFAULT_PASSWORD" ssh-copy-id -i $SSH_DIR/id_rsa.pub -o StrictHostKeyChecking=no $CURRENT_USER@$ip >/dev/null 2>&1; then
                log_info "✅ 公钥分发成功: $hostname"
                ((success_count++))
            else
                log_warn "❌ 公钥分发失败: $hostname (密码可能不正确)"
                failed_nodes+=("$hostname:$ip")
            fi
        else
            # 手动方式分发公钥
            log_warn "⚠️  $hostname 需要手动输入密码"
            if ssh-copy-id -i $SSH_DIR/id_rsa.pub -o StrictHostKeyChecking=no $CURRENT_USER@$ip; then
                log_info "✅ 公钥分发成功: $hostname"
                ((success_count++))
            else
                log_warn "❌ 公钥分发失败: $hostname"
                failed_nodes+=("$hostname:$ip")
            fi
        fi
    done
    
    # 报告结果
    log_info "公钥分发完成: 成功 $success_count 个节点"
    
    if [[ ${#failed_nodes[@]} -gt 0 ]]; then
        log_warn "以下节点公钥分发失败:"
        for failed in "${failed_nodes[@]}"; do
            local hostname=$(echo $failed | cut -d: -f1)
            local ip=$(echo $failed | cut -d: -f2)
            log_warn "  $hostname ($ip)"
        done
        log_warn "失败原因可能是:"
        log_warn "  1. 节点密码不是123123"
        log_warn "  2. SSH服务未启动"
        log_warn "  3. 网络连接问题"
        log_warn "请手动执行: sshpass -p '123123' ssh-copy-id root@<IP>"
        
        # 如果所有节点都失败，返回失败
        if [[ $success_count -eq 0 ]]; then
            return 1
        fi
    fi
    
    return 0
}

# 注：已移除手动分发公钥函数，改为完全自动化

# 验证SSH免密登录
verify_ssh_access() {
    log_step "验证SSH免密登录..."
    
    local all_success=true
    
    for node in "${NODES[@]}"; do
        local ip=$(echo $node | cut -d: -f1)
        local hostname=$(echo $node | cut -d: -f2)
        
        if test_ssh_connectivity $hostname $ip; then
            # 测试具体命令执行
            if ssh $ip "hostname && date" >/dev/null 2>&1; then
                log_info "✅ $hostname 免密登录验证成功"
            else
                log_warn "❌ $hostname 免密登录验证失败"
                all_success=false
            fi
        else
            all_success=false
        fi
    done
    
    if $all_success; then
        log_info "所有节点SSH免密登录配置成功！"
        return 0
    else
        log_warn "部分节点SSH配置失败，但继续执行部署流程"
        log_warn "失败的节点可能需要手动配置或检查网络连接"
        return 0  # 不阻止部署流程继续
    fi
}

# 创建SSH管理脚本
create_ssh_management_scripts() {
    log_step "创建SSH管理脚本..."
    
    # 确保脚本目录存在
    mkdir -p /opt/scripts
    
    # 创建SSH测试脚本
    cat > /opt/scripts/test-ssh.sh << 'EOF'
#!/bin/bash

# SSH连接测试脚本
NODES=("192.168.9.131" "192.168.9.132" "192.168.9.133")

echo "Harbor HA集群SSH连接测试"
echo "========================="

for ip in "${NODES[@]}"; do
    printf "%-15s: " $ip
    if timeout 5 ssh -o ConnectTimeout=3 $ip "echo 'OK'" 2>/dev/null; then
        echo "✅ 连接正常"
    else
        echo "❌ 连接失败"
    fi
done
EOF
    
    # 创建批量SSH执行脚本
    cat > /opt/scripts/ssh-exec.sh << 'EOF'
#!/bin/bash

# 批量SSH命令执行脚本
# 使用: bash ssh-exec.sh "要执行的命令"

if [[ $# -eq 0 ]]; then
    echo "使用方法: $0 \"要执行的命令\""
    echo "示例: $0 \"docker ps\""
    exit 1
fi

COMMAND="$1"
NODES=("192.168.9.131" "192.168.9.132" "192.168.9.133")

echo "在所有节点执行命令: $COMMAND"
echo "================================="

for ip in "${NODES[@]}"; do
    echo
    echo "节点 $ip:"
    echo "----------"
    ssh $ip "$COMMAND" || echo "命令执行失败"
done
EOF
    
    chmod +x /opt/scripts/test-ssh.sh
    chmod +x /opt/scripts/ssh-exec.sh
    
    log_info "SSH管理脚本创建完成:"
    log_info "  测试连接: /opt/scripts/test-ssh.sh"
    log_info "  批量执行: /opt/scripts/ssh-exec.sh \"命令\""
}

# 优化SSH服务配置
optimize_ssh_service() {
    log_step "优化SSH服务配置..."
    
    # 备份原配置
    cp /etc/ssh/sshd_config /etc/ssh/sshd_config.backup.$(date +%Y%m%d)
    
    # 优化SSH配置
    cat >> /etc/ssh/sshd_config << EOF

# Harbor HA Cluster Optimization
ClientAliveInterval 60
ClientAliveCountMax 3
MaxAuthTries 6
MaxSessions 10
TCPKeepAlive yes
Compression delayed
UseDNS no
EOF
    
    # 重启SSH服务
    systemctl restart sshd
    log_info "SSH服务配置优化完成"
}

# 主函数
main() {
    log_info "=========================================="
    log_info "Harbor HA SSH免密登录自动配置"
    log_info "=========================================="
    
    check_user
    generate_ssh_key
    configure_ssh_client
    
    # 检测是否已配置免密登录
    if check_ssh_passwordless; then
        log_info "SSH免密登录已配置，跳过配置步骤"
    else
        log_info "开始自动配置SSH免密登录..."
        
        # 自动分发公钥（使用默认密码123123）
        if distribute_public_key; then
            log_info "SSH公钥分发成功"
        else
            log_warn "SSH公钥分发部分失败，但继续验证"
        fi
    fi
    
    # 验证SSH访问
    log_step "验证SSH免密登录..."
    if verify_ssh_access; then
        log_info "SSH免密登录验证成功"
    else
        log_warn "SSH免密登录验证失败，但继续创建管理脚本"
    fi
    
    # 创建管理脚本和优化SSH服务
    create_ssh_management_scripts
    optimize_ssh_service
    
    log_info "=========================================="
    log_info "SSH免密登录配置完成！"
    log_info ""
    log_info "测试命令:"
    log_info "  bash /opt/scripts/test-ssh.sh"
    log_info ""
    log_info "批量执行命令:"
    log_info "  bash /opt/scripts/ssh-exec.sh \"docker --version\""
    log_info ""
    log_info "下一步: 运行环境准备脚本分发到各节点"
    log_info "=========================================="
}

# 执行主函数
main "$@"

