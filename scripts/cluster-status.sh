#!/bin/bash

###############################################################################
# Harbor HA 集群状态检查脚本
# 作用: 检查Harbor高可用集群的详细状态
# 使用: bash cluster-status.sh
###############################################################################

# 颜色输出
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
BOLD='\033[1m'
NC='\033[0m'

# 配置
VIP="192.168.9.130"
HARBOR_DOMAIN="glowan.harbor.com"
NODES=("192.168.9.131:harbor-master" "192.168.9.132:harbor-slave1" "192.168.9.133:harbor-slave2")

# 输出函数
print_header() {
    echo -e "${BLUE}${BOLD}$1${NC}"
    echo -e "${BLUE}$(printf '=%.0s' {1..60})${NC}"
}

print_ok() {
    echo -e "  ${GREEN}✅ $1${NC}"
}

print_warn() {
    echo -e "  ${YELLOW}⚠️  $1${NC}"
}

print_error() {
    echo -e "  ${RED}❌ $1${NC}"
}

print_info() {
    echo -e "  ${BLUE}ℹ️  $1${NC}"
}

# 检查VIP状态
check_vip_status() {
    print_header "VIP与域名状态检查"
    
    if ping -c 2 -W 3 $VIP >/dev/null 2>&1; then
        print_ok "VIP ($VIP) 网络可达"
    else
        print_error "VIP ($VIP) 网络不可达"
    fi
    
    # 检查域名解析
    if ping -c 2 -W 3 $HARBOR_DOMAIN >/dev/null 2>&1; then
        print_ok "域名 ($HARBOR_DOMAIN) 解析正常"
    else
        print_warn "域名 ($HARBOR_DOMAIN) 解析异常"
    fi
    
    # 检查HTTP服务 (通过域名)
    if curl -f -m 5 http://$HARBOR_DOMAIN/api/v2.0/systeminfo >/dev/null 2>&1; then
        print_ok "HTTP服务正常 ($HARBOR_DOMAIN)"
    else
        print_warn "HTTP服务异常 ($HARBOR_DOMAIN)"
    fi
    
    # 检查HTTPS服务 (通过域名)
    if curl -f -k -m 5 https://$HARBOR_DOMAIN/api/v2.0/systeminfo >/dev/null 2>&1; then
        print_ok "HTTPS服务正常 ($HARBOR_DOMAIN)"
    else
        print_warn "HTTPS服务异常 ($HARBOR_DOMAIN)"
    fi
    
    echo
}

# 检查各节点状态
check_nodes_status() {
    print_header "节点状态检查"
    
    for node in "${NODES[@]}"; do
        local ip=$(echo $node | cut -d: -f1)
        local name=$(echo $node | cut -d: -f2)
        
        echo -e "${BOLD}节点: $name ($ip)${NC}"
        
        # SSH连接检查
        if timeout 5 ssh -o ConnectTimeout=3 $ip "echo 'OK'" >/dev/null 2>&1; then
            print_ok "SSH连接正常"
            
            # 系统负载
            local load=$(ssh $ip "uptime | awk -F'load average:' '{print \$2}' | awk '{print \$1}' | sed 's/,//'" 2>/dev/null)
            print_info "系统负载: $load"
            
            # 内存使用
            local memory=$(ssh $ip "free | grep Mem | awk '{printf \"%.1f%%\", \$3/\$2 * 100.0}'" 2>/dev/null)
            print_info "内存使用: $memory"
            
            # 磁盘使用
            local disk=$(ssh $ip "df -h / | tail -1 | awk '{print \$5}'" 2>/dev/null)
            print_info "磁盘使用: $disk"
            
        else
            print_error "SSH连接失败"
        fi
        echo
    done
}

# 检查Harbor服务状态
check_harbor_services() {
    print_header "Harbor服务状态"
    
    for node in "${NODES[@]}"; do
        local ip=$(echo $node | cut -d: -f1)
        local name=$(echo $node | cut -d: -f2)
        
        echo -e "${BOLD}节点: $name ($ip)${NC}"
        
        if timeout 5 ssh -o ConnectTimeout=3 $ip "echo 'OK'" >/dev/null 2>&1; then
            
            # Harbor Core
            if ssh $ip "docker ps | grep -q harbor-core" 2>/dev/null; then
                print_ok "Harbor Core服务运行中"
            else
                print_error "Harbor Core服务异常"
            fi
            
            # Harbor Registry
            if ssh $ip "docker ps | grep -q harbor-registry" 2>/dev/null; then
                print_ok "Harbor Registry服务运行中"
            else
                print_error "Harbor Registry服务异常"
            fi
            
            # Harbor Portal
            if ssh $ip "docker ps | grep -q harbor-portal" 2>/dev/null; then
                print_ok "Harbor Portal服务运行中"
            else
                print_error "Harbor Portal服务异常"
            fi
            
            # Harbor JobService
            if ssh $ip "docker ps | grep -q harbor-jobservice" 2>/dev/null; then
                print_ok "Harbor JobService服务运行中"
            else
                print_warn "Harbor JobService服务异常"
            fi
            
            # API健康检查
            if curl -f -k -m 5 https://$ip/api/v2.0/systeminfo >/dev/null 2>&1; then
                local version=$(curl -s -k https://$ip/api/v2.0/systeminfo 2>/dev/null | jq -r '.harbor_version' 2>/dev/null || echo "unknown")
                print_ok "API服务正常 (版本: $version)"
            else
                print_warn "API服务异常"
            fi
            
        else
            print_error "节点不可达，跳过服务检查"
        fi
        echo
    done
}

# 检查Keepalived状态
check_keepalived_status() {
    print_header "Keepalived高可用状态"
    
    local current_master=""
    
    for node in "${NODES[@]}"; do
        local ip=$(echo $node | cut -d: -f1)
        local name=$(echo $node | cut -d: -f2)
        
        echo -e "${BOLD}节点: $name ($ip)${NC}"
        
        if timeout 5 ssh -o ConnectTimeout=3 $ip "echo 'OK'" >/dev/null 2>&1; then
            
            # Keepalived服务状态
            if ssh $ip "systemctl is-active keepalived" >/dev/null 2>&1; then
                print_ok "Keepalived服务运行中"
                
                # 检查是否持有VIP
                if ssh $ip "ip addr show | grep -q $VIP" 2>/dev/null; then
                    current_master="$name ($ip)"
                    print_ok "当前MASTER (持有VIP)"
                else
                    print_info "当前BACKUP"
                fi
                
                # 检查VRRP状态
                local vrrp_state=$(ssh $ip "journalctl -u keepalived --since='1 minute ago' | tail -5 | grep -o 'Entering [A-Z]*' | tail -1 | awk '{print \$2}' || echo 'UNKNOWN'" 2>/dev/null)
                print_info "VRRP状态: $vrrp_state"
                
            else
                print_error "Keepalived服务未运行"
            fi
            
        else
            print_error "节点不可达"
        fi
        echo
    done
    
    if [[ -n "$current_master" ]]; then
        print_info "当前MASTER节点: $current_master"
    else
        print_error "未找到MASTER节点"
    fi
    echo
}

# 检查数据库状态
check_database_status() {
    print_header "数据库状态检查"
    
    local master_ip="192.168.9.131"
    
    if timeout 5 ssh -o ConnectTimeout=3 $master_ip "echo 'OK'" >/dev/null 2>&1; then
        
        # PostgreSQL主库状态
        if ssh $master_ip "docker exec harbor-postgres pg_isready -U harbor" >/dev/null 2>&1; then
            print_ok "PostgreSQL主库连接正常"
            
            # 数据库版本
            local pg_version=$(ssh $master_ip "docker exec harbor-postgres psql -U harbor -t -c 'SELECT version();'" 2>/dev/null | grep PostgreSQL | awk '{print $2}' || echo "unknown")
            print_info "PostgreSQL版本: $pg_version"
            
            # 数据库大小
            local db_size=$(ssh $master_ip "docker exec harbor-postgres psql -U harbor -t -c \"SELECT pg_size_pretty(pg_database_size('harbor'));\"" 2>/dev/null | xargs || echo "unknown")
            print_info "Harbor数据库大小: $db_size"
            
            # 连接数
            local connections=$(ssh $master_ip "docker exec harbor-postgres psql -U harbor -t -c 'SELECT count(*) FROM pg_stat_activity;'" 2>/dev/null | xargs || echo "0")
            print_info "当前连接数: $connections"
            
            # 主从复制状态（如果配置了）
            local replication=$(ssh $master_ip "docker exec harbor-postgres psql -U harbor -t -c 'SELECT count(*) FROM pg_stat_replication;'" 2>/dev/null | xargs || echo "0")
            if [[ "$replication" -gt 0 ]]; then
                print_ok "主从复制正常 ($replication 个从库)"
            else
                print_warn "未配置主从复制"
            fi
            
        else
            print_error "PostgreSQL主库连接失败"
        fi
        
    else
        print_error "主节点不可达，跳过数据库检查"
    fi
    echo
}

# 检查Redis状态
check_redis_status() {
    print_header "Redis缓存状态"
    
    local master_ip="192.168.9.131"
    
    if timeout 5 ssh -o ConnectTimeout=3 $master_ip "echo 'OK'" >/dev/null 2>&1; then
        
        # Redis连接测试
        if ssh $master_ip "docker exec harbor-redis redis-cli -a RedisHA123 ping" >/dev/null 2>&1; then
            print_ok "Redis连接正常"
            
            # Redis版本
            local redis_version=$(ssh $master_ip "docker exec harbor-redis redis-cli -a RedisHA123 info server | grep redis_version | cut -d: -f2" 2>/dev/null | tr -d '\r' || echo "unknown")
            print_info "Redis版本: $redis_version"
            
            # 内存使用
            local used_memory=$(ssh $master_ip "docker exec harbor-redis redis-cli -a RedisHA123 info memory | grep used_memory_human | cut -d: -f2" 2>/dev/null | tr -d '\r' || echo "unknown")
            print_info "内存使用: $used_memory"
            
            # 连接数
            local connected_clients=$(ssh $master_ip "docker exec harbor-redis redis-cli -a RedisHA123 info clients | grep connected_clients | cut -d: -f2" 2>/dev/null | tr -d '\r' || echo "0")
            print_info "连接客户端数: $connected_clients"
            
            # 键数量统计
            local total_keys=0
            for db in {1..5}; do
                local keys=$(ssh $master_ip "docker exec harbor-redis redis-cli -a RedisHA123 -n $db dbsize" 2>/dev/null || echo "0")
                total_keys=$((total_keys + keys))
            done
            print_info "总键数量: $total_keys"
            
        else
            print_error "Redis连接失败"
        fi
        
    else
        print_error "主节点不可达，跳过Redis检查"
    fi
    echo
}

# 检查Nginx负载均衡状态
check_nginx_status() {
    print_header "Nginx负载均衡状态"
    
    local lb_ip="192.168.9.133"
    
    if timeout 5 ssh -o ConnectTimeout=3 $lb_ip "echo 'OK'" >/dev/null 2>&1; then
        
        # Nginx服务状态
        if ssh $lb_ip "systemctl is-active nginx" >/dev/null 2>&1; then
            print_ok "Nginx服务运行中"
            
            # Nginx版本
            local nginx_version=$(ssh $lb_ip "nginx -v 2>&1 | grep -o 'nginx/[0-9.]*'" 2>/dev/null || echo "unknown")
            print_info "Nginx版本: $nginx_version"
            
            # 配置语法检查
            if ssh $lb_ip "nginx -t" >/dev/null 2>&1; then
                print_ok "Nginx配置语法正确"
            else
                print_error "Nginx配置语法错误"
            fi
            
            # 后端服务器状态（简单检查）
            local backend_count=0
            for backend_ip in "192.168.9.131" "192.168.9.132" "192.168.9.133"; do
                if curl -f -m 3 http://$backend_ip/api/v2.0/systeminfo >/dev/null 2>&1; then
                    ((backend_count++))
                fi
            done
            print_info "可用后端服务器: $backend_count/3"
            
        else
            print_error "Nginx服务未运行"
        fi
        
    else
        print_error "负载均衡节点不可达"
    fi
    echo
}

# 检查存储状态
check_storage_status() {
    print_header "存储状态检查"
    
    for node in "${NODES[@]}"; do
        local ip=$(echo $node | cut -d: -f1)
        local name=$(echo $node | cut -d: -f2)
        
        echo -e "${BOLD}节点: $name ($ip)${NC}"
        
        if timeout 5 ssh -o ConnectTimeout=3 $ip "echo 'OK'" >/dev/null 2>&1; then
            
            # Harbor数据目录
            local harbor_size=$(ssh $ip "du -sh /opt/harbor/data 2>/dev/null | awk '{print \$1}' || echo '0B'" 2>/dev/null)
            print_info "Harbor数据大小: $harbor_size"
            
            # Docker镜像存储
            local docker_size=$(ssh $ip "docker system df | grep Images | awk '{print \$3}' || echo '0B'" 2>/dev/null)
            print_info "Docker镜像大小: $docker_size"
            
            # 检查存储权限
            if ssh $ip "test -w /opt/harbor/data" 2>/dev/null; then
                print_ok "存储目录权限正常"
            else
                print_warn "存储目录权限异常"
            fi
            
        else
            print_error "节点不可达"
        fi
        echo
    done
}

# 性能统计
show_performance_stats() {
    print_header "性能统计信息"
    
    # 尝试获取Harbor指标 (使用域名)
    if curl -f -k -m 5 https://$HARBOR_DOMAIN/api/v2.0/systeminfo >/dev/null 2>&1; then
        
        # 系统信息
        local system_info=$(curl -s -k https://$HARBOR_DOMAIN/api/v2.0/systeminfo 2>/dev/null)
        if [[ -n "$system_info" ]]; then
            local harbor_version=$(echo "$system_info" | jq -r '.harbor_version // "unknown"' 2>/dev/null)
            local registry_url=$(echo "$system_info" | jq -r '.registry_url // "unknown"' 2>/dev/null)
            
            print_info "Harbor版本: $harbor_version"
            print_info "Registry地址: $registry_url"
            print_info "访问域名: $HARBOR_DOMAIN"
        fi
        
        # API响应时间测试
        local start_time=$(date +%s%N)
        curl -f -k -m 5 https://$HARBOR_DOMAIN/api/v2.0/systeminfo >/dev/null 2>&1
        local end_time=$(date +%s%N)
        local response_time=$(( (end_time - start_time) / 1000000 ))
        
        if [[ $response_time -lt 1000 ]]; then
            print_ok "API响应时间: ${response_time}ms"
        elif [[ $response_time -lt 3000 ]]; then
            print_warn "API响应时间: ${response_time}ms (较慢)"
        else
            print_error "API响应时间: ${response_time}ms (过慢)"
        fi
        
    else
        print_warn "无法获取性能统计信息"
    fi
    echo
}

# 显示建议和警告
show_recommendations() {
    print_header "系统建议"
    
    # 检查各种条件并给出建议
    local recommendations=()
    
    # 检查负载
    for node in "${NODES[@]}"; do
        local ip=$(echo $node | cut -d: -f1)
        if timeout 3 ssh -o ConnectTimeout=2 $ip "echo 'OK'" >/dev/null 2>&1; then
            local load=$(ssh $ip "uptime | awk -F'load average:' '{print \$2}' | awk '{print \$1}' | sed 's/,//'" 2>/dev/null)
            if [[ -n "$load" ]] && (( $(echo "$load > 2.0" | bc -l 2>/dev/null || echo 0) )); then
                recommendations+=("节点 $ip 负载较高 ($load)，建议检查资源使用情况")
            fi
        fi
    done
    
    # 检查VIP切换历史
    local master_ip=""
    for node in "${NODES[@]}"; do
        local ip=$(echo $node | cut -d: -f1)
        if timeout 3 ssh -o ConnectTimeout=2 $ip "ip addr show | grep -q $VIP" 2>/dev/null; then
            master_ip="$ip"
            break
        fi
    done
    
    if [[ "$master_ip" != "192.168.9.131" ]]; then
        recommendations+=("VIP当前在非主节点 ($master_ip)，可能发生过故障切换")
    fi
    
    # 输出建议
    if [[ ${#recommendations[@]} -eq 0 ]]; then
        print_ok "系统运行状态良好，暂无特殊建议"
    else
        for rec in "${recommendations[@]}"; do
            print_warn "$rec"
        done
    fi
    echo
}

# 主函数
main() {
    clear
    echo -e "${BLUE}${BOLD}"
    echo "Harbor HA 集群状态检查报告"
    echo "生成时间: $(date)"
    echo -e "${NC}"
    echo
    
    check_vip_status
    check_nodes_status
    check_harbor_services
    check_keepalived_status
    check_database_status
    check_redis_status
    check_nginx_status
    check_storage_status
    show_performance_stats
    show_recommendations
    
    print_header "检查完成"
    echo -e "${GREEN}Harbor HA 集群状态检查完成！${NC}"
    echo -e "${BLUE}建议定期运行此脚本监控集群状态${NC}"
    echo
}

# 执行主函数
main "$@"
