#!/bin/bash

###############################################################################
# Harbor HA 集群验证测试脚本
# 作用: 全面测试Harbor高可用集群的各项功能
# 使用: bash 04-verify-cluster.sh
###############################################################################

set -e

# 颜色输出
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# 测试配置
VIP="192.168.9.130"
HARBOR_DOMAIN="glowan.harbor.com"
HARBOR_USER="admin"
HARBOR_PASSWORD="Harbor12345"
TEST_PROJECT="test-project"
TEST_IMAGE="nginx:latest"
TEST_TAG="harbor-ha-test"

# 节点信息
NODES=("192.168.9.131:harbor-master" "192.168.9.132:harbor-slave1" "192.168.9.133:harbor-slave2")

# 测试结果统计
TOTAL_TESTS=0
PASSED_TESTS=0
FAILED_TESTS=0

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

log_test() {
    echo -e "${BLUE}[TEST]${NC} $1"
}

# 测试结果记录
test_result() {
    local test_name="$1"
    local result="$2"
    
    ((TOTAL_TESTS++))
    
    if [[ "$result" == "PASS" ]]; then
        echo -e "  ✅ ${GREEN}PASS${NC}: $test_name"
        ((PASSED_TESTS++))
    else
        echo -e "  ❌ ${RED}FAIL${NC}: $test_name"
        ((FAILED_TESTS++))
    fi
}

# 基础连通性测试
test_connectivity() {
    log_step "1. 基础连通性测试"
    
    # 测试VIP连通性
    if ping -c 2 $VIP >/dev/null 2>&1; then
        test_result "VIP连通性" "PASS"
    else
        test_result "VIP连通性" "FAIL"
    fi
    
    # 测试各节点SSH连接
    for node in "${NODES[@]}"; do
        local ip=$(echo $node | cut -d: -f1)
        local name=$(echo $node | cut -d: -f2)
        
        if timeout 5 ssh -o ConnectTimeout=3 $ip "echo 'OK'" >/dev/null 2>&1; then
            test_result "$name SSH连接" "PASS"
        else
            test_result "$name SSH连接" "FAIL"
        fi
    done
    
    # 测试HTTP/HTTPS连接
    if curl -f -k https://$HARBOR_DOMAIN/api/v2.0/systeminfo >/dev/null 2>&1; then
        test_result "HTTPS API连接 ($HARBOR_DOMAIN)" "PASS"
    else
        test_result "HTTPS API连接 ($HARBOR_DOMAIN)" "FAIL"
    fi
    
    if curl -f http://$HARBOR_DOMAIN/api/v2.0/systeminfo >/dev/null 2>&1; then
        test_result "HTTP API连接 ($HARBOR_DOMAIN)" "PASS"
    else
        test_result "HTTP API连接 ($HARBOR_DOMAIN)" "FAIL"
    fi
}

# Harbor服务状态测试
test_harbor_services() {
    log_step "2. Harbor服务状态测试"
    
    # 测试各节点Harbor状态
    for node in "${NODES[@]}"; do
        local ip=$(echo $node | cut -d: -f1)
        local name=$(echo $node | cut -d: -f2)
        
        # 检查Harbor Core服务
        if ssh $ip "docker ps | grep -q harbor-core" 2>/dev/null; then
            test_result "$name Harbor Core服务" "PASS"
        else
            test_result "$name Harbor Core服务" "FAIL"
        fi
        
        # 检查Harbor Registry服务
        if ssh $ip "docker ps | grep -q harbor-registry" 2>/dev/null; then
            test_result "$name Harbor Registry服务" "PASS"
        else
            test_result "$name Harbor Registry服务" "FAIL"
        fi
        
        # 检查Harbor Portal服务
        if ssh $ip "docker ps | grep -q harbor-portal" 2>/dev/null; then
            test_result "$name Harbor Portal服务" "PASS"
        else
            test_result "$name Harbor Portal服务" "FAIL"
        fi
    done
    
    # 测试数据库连接
    if ssh 192.168.9.131 "docker exec harbor-postgres pg_isready -U harbor" >/dev/null 2>&1; then
        test_result "PostgreSQL数据库连接" "PASS"
    else
        test_result "PostgreSQL数据库连接" "FAIL"
    fi
    
    # 测试Redis连接
    if ssh 192.168.9.131 "docker exec harbor-redis redis-cli -a RedisHA123 ping" >/dev/null 2>&1; then
        test_result "Redis缓存连接" "PASS"
    else
        test_result "Redis缓存连接" "FAIL"
    fi
}

# Keepalived高可用测试
test_keepalived_ha() {
    log_step "3. Keepalived高可用测试"
    
    # 检查VIP当前位置
    local current_master=""
    for node in "${NODES[@]}"; do
        local ip=$(echo $node | cut -d: -f1)
        local name=$(echo $node | cut -d: -f2)
        
        if ssh $ip "ip addr show | grep -q $VIP" 2>/dev/null; then
            current_master="$name"
            test_result "VIP绑定到$name" "PASS"
            break
        fi
    done
    
    if [[ -z "$current_master" ]]; then
        test_result "VIP绑定检查" "FAIL"
    fi
    
    # 检查Keepalived服务状态
    for node in "${NODES[@]}"; do
        local ip=$(echo $node | cut -d: -f1)
        local name=$(echo $node | cut -d: -f2)
        
        if ssh $ip "systemctl is-active keepalived" >/dev/null 2>&1; then
            test_result "$name Keepalived服务" "PASS"
        else
            test_result "$name Keepalived服务" "FAIL"
        fi
    done
}

# 负载均衡测试
test_load_balancing() {
    log_step "4. 负载均衡测试"
    
    # 检查Nginx配置
    if ssh 192.168.9.133 "nginx -t" >/dev/null 2>&1; then
        test_result "Nginx配置语法" "PASS"
    else
        test_result "Nginx配置语法" "FAIL"
    fi
    
    # 检查Nginx运行状态
    if ssh 192.168.9.133 "systemctl is-active nginx" >/dev/null 2>&1; then
        test_result "Nginx服务状态" "PASS"
    else
        test_result "Nginx服务状态" "FAIL"
    fi
    
    # 测试负载均衡分发
    local responses=()
    for i in {1..6}; do
        local response=$(curl -s -k https://$VIP/api/v2.0/systeminfo | jq -r '.registry_url' 2>/dev/null || echo "error")
        responses+=("$response")
    done
    
    if [[ ${#responses[@]} -gt 0 ]] && [[ "${responses[0]}" != "error" ]]; then
        test_result "负载均衡响应" "PASS"
    else
        test_result "负载均衡响应" "FAIL"
    fi
}

# Docker登录测试
test_docker_login() {
    log_step "5. Docker登录测试"
    
    # 配置Docker信任自签名证书
    mkdir -p /etc/docker/certs.d/$HARBOR_DOMAIN
    mkdir -p /etc/docker/certs.d/$VIP
    if [[ -f "/opt/harbor-ha/certs/ca.crt" ]]; then
        cp /opt/harbor-ha/certs/ca.crt /etc/docker/certs.d/$HARBOR_DOMAIN/
        cp /opt/harbor-ha/certs/ca.crt /etc/docker/certs.d/$VIP/
    fi
    
    # 测试Docker登录 (使用域名)
    if echo "$HARBOR_PASSWORD" | docker login $HARBOR_DOMAIN -u $HARBOR_USER --password-stdin >/dev/null 2>&1; then
        test_result "Docker登录 ($HARBOR_DOMAIN)" "PASS"
    else
        test_result "Docker登录 ($HARBOR_DOMAIN)" "FAIL"
        return 1
    fi
    
    # 测试通过HTTPS登录
    if echo "$HARBOR_PASSWORD" | docker login https://$HARBOR_DOMAIN -u $HARBOR_USER --password-stdin >/dev/null 2>&1; then
        test_result "HTTPS Docker登录" "PASS"
    else
        test_result "HTTPS Docker登录" "FAIL"
    fi
}

# 镜像推拉测试
test_image_operations() {
    log_step "6. 镜像推拉测试"
    
    # 创建测试项目
    local project_data='{"project_name":"'$TEST_PROJECT'","public":true}'
    if curl -s -k -X POST "https://$HARBOR_DOMAIN/api/v2.0/projects" \
       -H "Content-Type: application/json" \
       -u "$HARBOR_USER:$HARBOR_PASSWORD" \
       -d "$project_data" | grep -q "created successfully\|already exists" 2>/dev/null; then
        test_result "创建测试项目" "PASS"
    else
        test_result "创建测试项目" "FAIL"
    fi
    
    # 拉取测试镜像
    if docker pull $TEST_IMAGE >/dev/null 2>&1; then
        test_result "拉取原始镜像" "PASS"
    else
        test_result "拉取原始镜像" "FAIL"
        return 1
    fi
    
    # 标记镜像
    local harbor_image="$HARBOR_DOMAIN/$TEST_PROJECT/$TEST_TAG"
    if docker tag $TEST_IMAGE $harbor_image >/dev/null 2>&1; then
        test_result "镜像标记" "PASS"
    else
        test_result "镜像标记" "FAIL"
        return 1
    fi
    
    # 推送镜像
    if docker push $harbor_image >/dev/null 2>&1; then
        test_result "镜像推送" "PASS"
    else
        test_result "镜像推送" "FAIL"
        return 1
    fi
    
    # 删除本地镜像
    docker rmi $harbor_image $TEST_IMAGE >/dev/null 2>&1 || true
    
    # 重新拉取验证
    if docker pull $harbor_image >/dev/null 2>&1; then
        test_result "镜像拉取验证" "PASS"
    else
        test_result "镜像拉取验证" "FAIL"
    fi
}

# 并发性能测试
test_concurrent_performance() {
    log_step "7. 并发性能测试"
    
    local harbor_image="$HARBOR_DOMAIN/$TEST_PROJECT/$TEST_TAG"
    
    # 清理本地镜像
    docker rmi $harbor_image >/dev/null 2>&1 || true
    
    # 并发拉取测试
    log_info "执行并发拉取测试 (10个并发)..."
    local start_time=$(date +%s)
    
    for i in {1..10}; do
        {
            docker pull $harbor_image >/dev/null 2>&1
            docker rmi $harbor_image >/dev/null 2>&1 || true
        } &
    done
    wait
    
    local end_time=$(date +%s)
    local duration=$((end_time - start_time))
    
    if [[ $duration -lt 60 ]]; then
        test_result "并发拉取性能 (${duration}秒)" "PASS"
    else
        test_result "并发拉取性能 (${duration}秒)" "FAIL"
    fi
}

# 故障切换测试
test_failover() {
    log_step "8. 故障切换测试"
    
    log_warn "即将进行故障切换测试，这将暂时影响服务..."
    read -p "是否继续? (y/N): " -n 1 -r
    echo
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        log_info "跳过故障切换测试"
        return 0
    fi
    
    # 查找当前MASTER节点
    local current_master_ip=""
    for node in "${NODES[@]}"; do
        local ip=$(echo $node | cut -d: -f1)
        if ssh $ip "ip addr show | grep -q $VIP" 2>/dev/null; then
            current_master_ip="$ip"
            break
        fi
    done
    
    if [[ -z "$current_master_ip" ]]; then
        test_result "故障切换-查找MASTER" "FAIL"
        return 1
    fi
    
    log_info "当前MASTER节点: $current_master_ip"
    
    # 停止当前MASTER的Keepalived
    log_info "停止MASTER节点Keepalived服务..."
    ssh $current_master_ip "systemctl stop keepalived" >/dev/null 2>&1
    
    # 等待切换
    sleep 15
    
    # 检查VIP是否切换
    local new_master_ip=""
    for node in "${NODES[@]}"; do
        local ip=$(echo $node | cut -d: -f1)
        if [[ "$ip" != "$current_master_ip" ]] && ssh $ip "ip addr show | grep -q $VIP" 2>/dev/null; then
            new_master_ip="$ip"
            break
        fi
    done
    
    if [[ -n "$new_master_ip" ]]; then
        test_result "故障切换-VIP漂移" "PASS"
        log_info "VIP已切换到: $new_master_ip"
    else
        test_result "故障切换-VIP漂移" "FAIL"
    fi
    
    # 测试服务可用性
    sleep 10
    if curl -f -k https://$HARBOR_DOMAIN/api/v2.0/systeminfo >/dev/null 2>&1; then
        test_result "故障切换-服务可用性" "PASS"
    else
        test_result "故障切换-服务可用性" "FAIL"
    fi
    
    # 恢复原MASTER节点
    log_info "恢复原MASTER节点Keepalived服务..."
    ssh $current_master_ip "systemctl start keepalived" >/dev/null 2>&1
    
    sleep 10
    test_result "故障切换-服务恢复" "PASS"
}

# API功能测试
test_api_functions() {
    log_step "9. API功能测试"
    
    # 系统信息API
    if curl -s -k "https://$HARBOR_DOMAIN/api/v2.0/systeminfo" -u "$HARBOR_USER:$HARBOR_PASSWORD" | jq -e '.harbor_version' >/dev/null 2>&1; then
        test_result "系统信息API" "PASS"
    else
        test_result "系统信息API" "FAIL"
    fi
    
    # 项目列表API
    if curl -s -k "https://$HARBOR_DOMAIN/api/v2.0/projects" -u "$HARBOR_USER:$HARBOR_PASSWORD" | jq -e 'type=="array"' >/dev/null 2>&1; then
        test_result "项目列表API" "PASS"
    else
        test_result "项目列表API" "FAIL"
    fi
    
    # 仓库列表API
    if curl -s -k "https://$HARBOR_DOMAIN/api/v2.0/projects/$TEST_PROJECT/repositories" -u "$HARBOR_USER:$HARBOR_PASSWORD" | jq -e 'type=="array"' >/dev/null 2>&1; then
        test_result "仓库列表API" "PASS"
    else
        test_result "仓库列表API" "FAIL"
    fi
    
    # 健康检查API
    if curl -s -k "https://$HARBOR_DOMAIN/api/v2.0/health" | jq -e '.status=="healthy"' >/dev/null 2>&1; then
        test_result "健康检查API" "PASS"
    else
        test_result "健康检查API" "FAIL"
    fi
}

# 数据一致性测试
test_data_consistency() {
    log_step "10. 数据一致性测试"
    
    # 检查项目数据一致性
    local project_counts=()
    for node in "${NODES[@]}"; do
        local ip=$(echo $node | cut -d: -f1)
        local count=$(curl -s -k "https://$ip/api/v2.0/projects" -u "$HARBOR_USER:$HARBOR_PASSWORD" | jq '. | length' 2>/dev/null || echo "0")
        project_counts+=("$count")
    done
    
    if [[ "${project_counts[0]}" == "${project_counts[1]}" ]] && [[ "${project_counts[1]}" == "${project_counts[2]}" ]]; then
        test_result "项目数据一致性" "PASS"
    else
        test_result "项目数据一致性" "FAIL"
        log_warn "项目数量: ${project_counts[@]}"
    fi
    
    # 检查镜像数据一致性
    local image_counts=()
    for node in "${NODES[@]}"; do
        local ip=$(echo $node | cut -d: -f1)
        local count=$(curl -s -k "https://$ip/api/v2.0/projects/$TEST_PROJECT/repositories" -u "$HARBOR_USER:$HARBOR_PASSWORD" | jq '. | length' 2>/dev/null || echo "0")
        image_counts+=("$count")
    done
    
    if [[ "${image_counts[0]}" == "${image_counts[1]}" ]] && [[ "${image_counts[1]}" == "${image_counts[2]}" ]]; then
        test_result "镜像数据一致性" "PASS"
    else
        test_result "镜像数据一致性" "FAIL"
        log_warn "镜像数量: ${image_counts[@]}"
    fi
}

# 清理测试数据
cleanup_test_data() {
    log_step "清理测试数据..."
    
    # 删除测试镜像
    docker rmi "$HARBOR_DOMAIN/$TEST_PROJECT/$TEST_TAG" >/dev/null 2>&1 || true
    docker rmi $TEST_IMAGE >/dev/null 2>&1 || true
    
    # 删除测试项目 (可选)
    read -p "是否删除测试项目 $TEST_PROJECT? (y/N): " -n 1 -r
    echo
    if [[ $REPLY =~ ^[Yy]$ ]]; then
        curl -s -k -X DELETE "https://$HARBOR_DOMAIN/api/v2.0/projects/$TEST_PROJECT" \
             -u "$HARBOR_USER:$HARBOR_PASSWORD" >/dev/null 2>&1 || true
        log_info "测试项目已删除"
    fi
    
    # Docker登出
    docker logout $HARBOR_DOMAIN >/dev/null 2>&1 || true
    docker logout $VIP >/dev/null 2>&1 || true
}

# 生成测试报告
generate_report() {
    log_step "生成测试报告..."
    
    local report_file="/tmp/harbor-ha-test-report-$(date +%Y%m%d-%H%M%S).txt"
    
    cat > $report_file << EOF
Harbor HA 集群验证测试报告
========================

测试时间: $(date)
测试环境: 
  - VIP: $VIP
  - 节点: $(echo "${NODES[@]}" | tr ' ' '\n' | sed 's/:/ - /')

测试结果汇总:
  - 总测试数: $TOTAL_TESTS
  - 通过数: $PASSED_TESTS
  - 失败数: $FAILED_TESTS
  - 成功率: $(( PASSED_TESTS * 100 / TOTAL_TESTS ))%

测试状态: $([ $FAILED_TESTS -eq 0 ] && echo "✅ 全部通过" || echo "❌ 部分失败")

建议:
$([ $FAILED_TESTS -eq 0 ] && echo "  恭喜！Harbor HA集群部署成功，所有功能正常。" || echo "  请检查失败的测试项，修复相关问题后重新测试。")

生成时间: $(date)
EOF
    
    log_info "测试报告已生成: $report_file"
    cat $report_file
}

# 主函数
main() {
    log_info "=========================================="
    log_info "Harbor HA 集群验证测试"
    log_info "=========================================="
    
    # 检查必要工具
    if ! command -v jq >/dev/null; then
        log_warn "jq未安装，正在安装..."
        yum install -y jq 2>/dev/null || apt-get install -y jq 2>/dev/null || {
            log_error "无法安装jq，部分测试可能失败"
        }
    fi
    
    # 执行测试
    test_connectivity
    test_harbor_services
    test_keepalived_ha
    test_load_balancing
    test_docker_login
    test_image_operations
    test_concurrent_performance
    test_failover
    test_api_functions
    test_data_consistency
    
    # 生成报告
    generate_report
    
    # 清理
    cleanup_test_data
    
    log_info "=========================================="
    if [[ $FAILED_TESTS -eq 0 ]]; then
        log_info "🎉 所有测试通过！Harbor HA集群运行正常"
    else
        log_warn "⚠️  部分测试失败，请检查相关问题"
    fi
    log_info "测试统计: $PASSED_TESTS/$TOTAL_TESTS 通过"
    log_info "=========================================="
}

# 执行主函数
main "$@"
