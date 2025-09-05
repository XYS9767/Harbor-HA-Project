#!/bin/bash

###############################################################################
# Harbor HA 公网部署脚本
# 作用: 将Harbor HA集群部署到公网服务器
# 使用: bash deploy-cloud.sh [域名] [邮箱]
###############################################################################

set -e

# 颜色输出
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# 默认配置
DOMAIN="${1:-harbor.example.com}"
EMAIL="${2:-admin@example.com}"
HARBOR_VERSION="v2.12.2"
HARBOR_ADMIN_PASSWORD="Harbor12345"

# 云服务器配置 (需要根据实际情况修改)
CLOUD_NODES=(
    "master:x.x.x.x"    # 主节点公网IP
    "slave1:y.y.y.y"    # 从节点1公网IP  
    "slave2:z.z.z.z"    # 从节点2公网IP
)

# 内网IP配置 (云服务器内网IP)
PRIVATE_IPS=(
    "10.0.1.10"  # 主节点内网IP
    "10.0.1.11"  # 从节点1内网IP
    "10.0.1.12"  # 从节点2内网IP
)

VIP="10.0.1.100"  # 内网VIP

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

# 检查参数
check_parameters() {
    log_step "检查部署参数..."
    
    if [[ -z "$DOMAIN" ]]; then
        log_error "请指定域名"
        echo "使用方法: $0 <域名> [邮箱]"
        echo "示例: $0 harbor.example.com admin@example.com"
        exit 1
    fi
    
    log_info "域名: $DOMAIN"
    log_info "邮箱: $EMAIL"
    
    # 检查域名解析
    if ! nslookup $DOMAIN >/dev/null 2>&1; then
        log_warn "域名解析失败，请确保DNS配置正确"
        read -p "是否继续? (y/N): " -n 1 -r
        echo
        if [[ ! $REPLY =~ ^[Yy]$ ]]; then
            exit 1
        fi
    fi
}

# 配置云服务器信息
configure_cloud_nodes() {
    log_step "配置云服务器信息..."
    
    echo "请更新以下云服务器配置:"
    echo "1. 修改 CLOUD_NODES 数组中的公网IP地址"
    echo "2. 修改 PRIVATE_IPS 数组中的内网IP地址"
    echo "3. 确保VIP地址在同一内网段"
    echo
    
    read -p "是否已完成配置? (y/N): " -n 1 -r
    echo
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        log_error "请先配置云服务器信息"
        exit 1
    fi
}

# 安装Let's Encrypt证书
install_letsencrypt_cert() {
    log_step "安装Let's Encrypt SSL证书..."
    
    # 在主节点安装证书
    local master_ip=$(echo ${CLOUD_NODES[0]} | cut -d: -f2)
    
    ssh root@$master_ip << EOF
# 安装certbot
if command -v yum >/dev/null; then
    yum install -y epel-release
    yum install -y certbot python3-certbot-nginx
elif command -v apt >/dev/null; then
    apt update
    apt install -y certbot python3-certbot-nginx
fi

# 停止可能占用80端口的服务
systemctl stop nginx 2>/dev/null || true
docker stop \$(docker ps -q) 2>/dev/null || true

# 申请证书
certbot certonly --standalone --agree-tos --email $EMAIL -d $DOMAIN

# 创建证书目录
mkdir -p /opt/harbor/certs

# 复制证书
cp /etc/letsencrypt/live/$DOMAIN/fullchain.pem /opt/harbor/certs/harbor.crt
cp /etc/letsencrypt/live/$DOMAIN/privkey.pem /opt/harbor/certs/harbor.key

# 设置权限
chmod 600 /opt/harbor/certs/harbor.key
chmod 644 /opt/harbor/certs/harbor.crt

# 配置自动续期
echo "0 3 * * * root certbot renew --quiet && systemctl reload nginx" >> /etc/crontab
EOF
    
    log_info "SSL证书安装完成"
}

# 生成云环境Harbor配置
generate_cloud_harbor_config() {
    log_step "生成云环境Harbor配置..."
    
    # 主节点配置
    cat > /tmp/harbor-cloud-master.yml << EOF
# Harbor云环境主节点配置
hostname: $DOMAIN

http:
  port: 80

https:
  port: 443
  certificate: /opt/harbor/certs/harbor.crt
  private_key: /opt/harbor/certs/harbor.key

harbor_admin_password: $HARBOR_ADMIN_PASSWORD

database:
  password: HarborDB123
  max_idle_conns: 100
  max_open_conns: 900

data_volume: /opt/harbor/data

trivy:
  ignore_unfixed: false
  skip_update: false
  offline_scan: false
  security_check: vuln
  insecure: false

jobservice:
  max_job_workers: 20

notification:
  webhook_job_max_retry: 3

chart:
  absolute_url: disabled

log:
  level: info
  local:
    rotate_count: 50
    rotate_size: 200M
    location: /opt/harbor/logs

_version: 2.12.2

proxy:
  http_proxy:
  https_proxy:
  no_proxy: 127.0.0.1,localhost,.local,.internal,${PRIVATE_IPS[0]},${PRIVATE_IPS[1]},${PRIVATE_IPS[2]}

external_database:
  harbor:
    host: localhost
    port: 5432
    db_name: harbor
    username: harbor
    password: HarborDB123
    ssl_mode: disable
  notary_signer:
    host: localhost
    port: 5432
    db_name: notary_signer
    username: harbor
    password: HarborDB123
  notary_server:
    host: localhost
    port: 5432
    db_name: notary_server
    username: harbor
    password: HarborDB123

external_redis:
  host: localhost:6379
  password: RedisHA123
  registry_db_index: 1
  jobservice_db_index: 2
  chartmuseum_db_index: 3
  trivy_db_index: 5
EOF
    
    # 从节点配置
    for i in {1..2}; do
        cat > /tmp/harbor-cloud-slave$i.yml << EOF
# Harbor云环境从节点$i配置
hostname: $DOMAIN

http:
  port: 80

https:
  port: 443
  certificate: /opt/harbor/certs/harbor.crt
  private_key: /opt/harbor/certs/harbor.key

harbor_admin_password: $HARBOR_ADMIN_PASSWORD

database:
  password: HarborDB123
  max_idle_conns: 50
  max_open_conns: 450

data_volume: /opt/harbor/data

trivy:
  ignore_unfixed: false
  skip_update: false
  offline_scan: false
  security_check: vuln
  insecure: false

jobservice:
  max_job_workers: 10

log:
  level: info
  local:
    rotate_count: 50
    rotate_size: 200M
    location: /opt/harbor/logs

_version: 2.12.2

proxy:
  http_proxy:
  https_proxy:
  no_proxy: 127.0.0.1,localhost,.local,.internal,${PRIVATE_IPS[0]},${PRIVATE_IPS[1]},${PRIVATE_IPS[2]}

external_database:
  harbor:
    host: ${PRIVATE_IPS[0]}
    port: 5432
    db_name: harbor
    username: harbor
    password: HarborDB123
    ssl_mode: disable
  notary_signer:
    host: ${PRIVATE_IPS[0]}
    port: 5432
    db_name: notary_signer
    username: harbor
    password: HarborDB123
  notary_server:
    host: ${PRIVATE_IPS[0]}
    port: 5432
    db_name: notary_server
    username: harbor
    password: HarborDB123

external_redis:
  host: ${PRIVATE_IPS[0]}:6379
  password: RedisHA123
  registry_db_index: 1
  jobservice_db_index: 2
  chartmuseum_db_index: 3
  trivy_db_index: 5
EOF
    done
    
    log_info "云环境配置文件生成完成"
}

# 配置云环境安全组
configure_security_groups() {
    log_step "配置云环境安全组..."
    
    cat << EOF
请在云服务商控制台配置以下安全组规则:

入站规则:
- 80/TCP: 0.0.0.0/0 (HTTP访问)
- 443/TCP: 0.0.0.0/0 (HTTPS访问)
- 22/TCP: 您的IP/32 (SSH管理)

内网规则:
- 5432/TCP: 内网互通 (PostgreSQL)
- 6379/TCP: 内网互通 (Redis)
- 2379-2380/TCP: 内网互通 (etcd，如果使用)

出站规则:
- ALL: 0.0.0.0/0 (允许所有出站)

VRRP协议:
- 协议: 112 (VRRP)
- 源: 内网段
EOF
    
    read -p "是否已完成安全组配置? (y/N): " -n 1 -r
    echo
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        log_error "请先配置安全组规则"
        exit 1
    fi
}

# 配置云负载均衡器
configure_cloud_lb() {
    log_step "配置云负载均衡器..."
    
    cat << EOF
建议使用云服务商的负载均衡器作为入口:

1. 创建应用型负载均衡器 (ALB/SLB)
2. 配置监听器:
   - HTTP:80 -> 后端组(3个Harbor节点)
   - HTTPS:443 -> 后端组(3个Harbor节点)
3. 配置健康检查:
   - 检查路径: /api/v2.0/systeminfo
   - 检查间隔: 10秒
   - 超时时间: 5秒
4. 绑定域名和SSL证书
5. 配置DNS解析到负载均衡器

如果不使用云负载均衡器，将继续使用Keepalived方案。
EOF
    
    read -p "是否使用云负载均衡器? (y/N): " -n 1 -r
    echo
    if [[ $REPLY =~ ^[Yy]$ ]]; then
        USE_CLOUD_LB=true
        log_info "将跳过Keepalived配置"
    else
        USE_CLOUD_LB=false
        log_info "将使用Keepalived方案"
    fi
}

# 部署到云服务器
deploy_to_cloud() {
    log_step "部署Harbor到云服务器..."
    
    # 复制部署脚本到各节点
    for i in "${!CLOUD_NODES[@]}"; do
        local node_info=${CLOUD_NODES[$i]}
        local node_name=$(echo $node_info | cut -d: -f1)
        local node_ip=$(echo $node_info | cut -d: -f2)
        
        log_info "部署到节点: $node_name ($node_ip)"
        
        # 复制项目文件
        scp -r Harbor-HA-Project root@$node_ip:/opt/
        
        # 复制配置文件
        if [[ $i -eq 0 ]]; then
            scp /tmp/harbor-cloud-master.yml root@$node_ip:/opt/Harbor-HA-Project/configs/harbor.yml
        else
            scp /tmp/harbor-cloud-slave$i.yml root@$node_ip:/opt/Harbor-HA-Project/configs/harbor.yml
        fi
        
        # 执行远程部署
        ssh root@$node_ip << EOF
cd /opt/Harbor-HA-Project

# 修改IP配置
sed -i 's/192.168.9.131/${PRIVATE_IPS[0]}/g' scripts/*.sh
sed -i 's/192.168.9.132/${PRIVATE_IPS[1]}/g' scripts/*.sh  
sed -i 's/192.168.9.133/${PRIVATE_IPS[2]}/g' scripts/*.sh
sed -i 's/192.168.9.130/$VIP/g' scripts/*.sh

# 执行环境准备
bash scripts/01-prepare-env.sh

# 如果是主节点，部署数据库和Harbor
if [[ $i -eq 0 ]]; then
    # 下载Harbor
    cd /opt && wget https://github.com/goharbor/harbor/releases/download/$HARBOR_VERSION/harbor-offline-installer-$HARBOR_VERSION.tgz
    tar -xzf harbor-offline-installer-$HARBOR_VERSION.tgz
    
    # 复制配置
    cp /opt/Harbor-HA-Project/configs/harbor.yml /opt/harbor/
    
    # 启动PostgreSQL
    docker run -d --name harbor-postgres --restart=unless-stopped -p 5432:5432 \\
        -e POSTGRES_USER=harbor -e POSTGRES_PASSWORD=HarborDB123 -e POSTGRES_DB=harbor \\
        -v /opt/harbor/data/postgresql:/var/lib/postgresql/data postgres:13
    
    sleep 30
    
    # 创建数据库
    docker exec harbor-postgres psql -U harbor -c "CREATE DATABASE notary_server;"
    docker exec harbor-postgres psql -U harbor -c "CREATE DATABASE notary_signer;"
    
    # 启动Redis
    docker run -d --name harbor-redis --restart=unless-stopped -p 6379:6379 \\
        -v /opt/harbor/data/redis:/data redis:7 redis-server --requirepass RedisHA123
    
    # 安装Harbor
    cd /opt/harbor && ./install.sh --with-trivy --with-chartmuseum
fi
EOF
        
        log_info "节点 $node_name 部署完成"
    done
}

# 配置云监控
configure_cloud_monitoring() {
    log_step "配置云监控..."
    
    cat << EOF
建议配置以下云监控指标:

1. 基础监控:
   - CPU使用率 > 80%
   - 内存使用率 > 85%
   - 磁盘使用率 > 90%
   - 网络流量异常

2. 应用监控:
   - Harbor服务可用性
   - API响应时间 > 5秒
   - Docker Registry错误率 > 5%

3. 业务监控:
   - 镜像推拉次数
   - 用户登录失败次数
   - 存储使用量增长

4. 告警通知:
   - 短信/邮件通知
   - 钉钉/企业微信集成
   - 自动故障切换

请在云服务商控制台配置相应的监控规则。
EOF
}

# 配置CDN加速
configure_cdn() {
    log_step "配置CDN加速..."
    
    cat << EOF
可选配置CDN加速来提升镜像拉取速度:

1. 创建CDN域名 (如: cdn.harbor.example.com)
2. 配置回源:
   - 回源地址: $DOMAIN
   - 回源协议: HTTPS
   - 回源端口: 443
3. 配置缓存规则:
   - /v2/*/blobs/* : 缓存1年
   - /v2/*/manifests/* : 缓存1天
   - 其他路径: 不缓存
4. 配置HTTPS:
   - 使用CDN提供的SSL证书
   - 强制HTTPS跳转
5. 更新Docker配置:
   - registry-mirrors: ["https://cdn.harbor.example.com"]

注意: CDN主要用于加速镜像拉取，推送操作建议直连Harbor。
EOF
}

# 生成云部署文档
generate_cloud_docs() {
    log_step "生成云部署文档..."
    
    cat > /tmp/harbor-cloud-deployment.md << EOF
# Harbor HA 云部署完成

## 部署信息

- **域名**: $DOMAIN
- **管理邮箱**: $EMAIL
- **Harbor版本**: $HARBOR_VERSION
- **部署时间**: $(date)

## 访问信息

- **Web界面**: https://$DOMAIN
- **管理员账号**: admin
- **管理员密码**: $HARBOR_ADMIN_PASSWORD
- **API地址**: https://$DOMAIN/api/v2.0

## 节点信息

$(for i in "${!CLOUD_NODES[@]}"; do
    local node_info=${CLOUD_NODES[$i]}
    local node_name=$(echo $node_info | cut -d: -f1)
    local node_ip=$(echo $node_info | cut -d: -f2)
    local private_ip=${PRIVATE_IPS[$i]}
    echo "- **$node_name**: $node_ip (内网: $private_ip)"
done)

## Docker使用

\`\`\`bash
# 登录Harbor
docker login $DOMAIN

# 推送镜像
docker tag nginx:latest $DOMAIN/library/nginx:latest
docker push $DOMAIN/library/nginx:latest

# 拉取镜像
docker pull $DOMAIN/library/nginx:latest
\`\`\`

## 管理命令

\`\`\`bash
# 查看集群状态
ssh root@$(echo ${CLOUD_NODES[0]} | cut -d: -f2) "bash /opt/Harbor-HA-Project/scripts/cluster-status.sh"

# 备份数据
ssh root@$(echo ${CLOUD_NODES[0]} | cut -d: -f2) "bash /opt/Harbor-HA-Project/scripts/backup.sh"
\`\`\`

## 监控地址

- **Prometheus**: https://$DOMAIN:9090 (如果启用)
- **Grafana**: https://$DOMAIN:3000 (如果启用)

## SSL证书续期

证书将自动续期，也可手动执行:

\`\`\`bash
ssh root@$(echo ${CLOUD_NODES[0]} | cut -d: -f2) "certbot renew"
\`\`\`

## 技术支持

如有问题，请联系运维团队或查看故障排查文档。

生成时间: $(date)
EOF
    
    log_info "云部署文档已生成: /tmp/harbor-cloud-deployment.md"
    cat /tmp/harbor-cloud-deployment.md
}

# 主函数
main() {
    log_info "=========================================="
    log_info "Harbor HA 云环境部署脚本"
    log_info "=========================================="
    
    check_parameters
    configure_cloud_nodes
    configure_security_groups
    configure_cloud_lb
    generate_cloud_harbor_config
    
    if [[ "$USE_CLOUD_LB" != "true" ]]; then
        install_letsencrypt_cert
    fi
    
    deploy_to_cloud
    configure_cloud_monitoring
    configure_cdn
    generate_cloud_docs
    
    log_info "=========================================="
    log_info "🎉 Harbor HA 云环境部署完成！"
    log_info ""
    log_info "访问地址: https://$DOMAIN"
    log_info "管理员: admin"
    log_info "密码: $HARBOR_ADMIN_PASSWORD"
    log_info ""
    log_info "部署文档: /tmp/harbor-cloud-deployment.md"
    log_info "=========================================="
}

# 执行主函数
main "$@"
