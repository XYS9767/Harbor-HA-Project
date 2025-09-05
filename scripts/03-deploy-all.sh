#!/bin/bash

###############################################################################
# Harbor HA 一键部署脚本
# 作用: 部署Harbor高可用集群 (3节点)
# 使用: bash 03-deploy-all.sh
###############################################################################

set -e

# 设置TERM环境变量以避免tput错误
export TERM=${TERM:-xterm}

# 颜色输出
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# 全局配置
HARBOR_VERSION="v2.12.2"
HARBOR_DOWNLOAD_URL="https://github.com/goharbor/harbor/releases/download/${HARBOR_VERSION}/harbor-offline-installer-${HARBOR_VERSION}.tgz"
WORK_DIR="/opt/harbor-ha"
HARBOR_ADMIN_PASSWORD="Harbor12345"
VIP="192.168.9.130"

# 节点配置
declare -A NODES=(
    ["harbor-master"]="192.168.9.131"
    ["harbor-slave1"]="192.168.9.132"
    ["harbor-slave2"]="192.168.9.133"
)

# 当前主机信息
CURRENT_IP=$(ip route get 8.8.8.8 | grep -oP 'src \K\S+')
CURRENT_HOSTNAME=$(hostname)

# 日志函数
log_info() {
    echo -e "$(date '+%Y-%m-%d %H:%M:%S CST'): ${GREEN}[INFO]${NC} $1"
}

log_warn() {
    echo -e "$(date '+%Y-%m-%d %H:%M:%S CST'): ${YELLOW}[WARN]${NC} $1"
}

log_error() {
    echo -e "$(date '+%Y-%m-%d %H:%M:%S CST'): ${RED}[ERROR]${NC} $1"
}

log_step() {
    echo -e "$(date '+%Y-%m-%d %H:%M:%S CST'): ${BLUE}[STEP]${NC} $1"
}

# 错误处理函数
handle_error() {
    local line_no=$1
    log_error "Harbor部署失败，请检查日志"
    log_info "清理临时文件..."
    cleanup_on_error
    exit 1
}

# 清理函数
cleanup_on_error() {
    # 清理可能的残留进程和文件
    log_info "正在清理临时资源..."
    
    # 可以添加具体的清理逻辑
    # 例如：停止已启动的容器、删除临时文件等
}

# 部署前清理函数
cleanup_before_deploy() {
    log_step "清理已存在的Harbor资源..."
    
    for node_name in "${!NODES[@]}"; do
        local node_ip=${NODES[$node_name]}
        log_info "清理节点: $node_name ($node_ip)"
        
        # 清理每个节点上的Harbor容器和资源
        ssh -T root@$node_ip << 'EOF' 2>/dev/null || true
export TERM=${TERM:-xterm}

# 停止Harbor服务
cd /opt/harbor 2>/dev/null && docker-compose down 2>/dev/null || true

# 清理Harbor相关容器
docker stop $(docker ps -aq --filter "name=harbor") 2>/dev/null || true
docker rm $(docker ps -aq --filter "name=harbor") 2>/dev/null || true

# 清理PostgreSQL和Redis容器
docker stop harbor-postgres harbor-redis 2>/dev/null || true
docker rm harbor-postgres harbor-redis 2>/dev/null || true

echo "节点清理完成"
EOF
    done
    
    log_info "资源清理完成"
}

# 设置错误处理
trap 'handle_error $LINENO' ERR

# 检查环境
check_prerequisites() {
    log_step "检查部署环境..."
    
    # 检查是否为root
    if [[ $EUID -ne 0 ]]; then
        log_error "此脚本需要root权限运行"
        exit 1
    fi
    
    # 检查Docker
    if ! command -v docker >/dev/null; then
        log_error "Docker未安装，请先运行 01-prepare-env.sh"
        exit 1
    fi
    
    # 检查Docker Compose
    if ! command -v docker-compose >/dev/null; then
        log_error "Docker Compose未安装，请先运行 01-prepare-env.sh"
        exit 1
    fi
    
    # 检查SSH连接
    for node_ip in "${NODES[@]}"; do
        if ! timeout 5 ssh -o ConnectTimeout=3 $node_ip "echo 'OK'" >/dev/null 2>&1; then
            log_error "SSH连接失败: $node_ip，请先运行 02-setup-ssh.sh"
            exit 1
        fi
    done
    
    log_info "环境检查通过"
}

# 创建工作目录
prepare_workspace() {
    log_step "准备工作空间..."
    
    mkdir -p $WORK_DIR/{downloads,configs,scripts,certs}
    cd $WORK_DIR
    
    log_info "工作目录: $WORK_DIR"
}

# 下载Harbor安装包
download_harbor() {
    log_step "下载Harbor安装包..."
    
    cd $WORK_DIR/downloads
    
    if [[ -f "harbor-offline-installer-${HARBOR_VERSION}.tgz" ]]; then
        log_info "Harbor安装包已存在"
    else
        log_info "下载Harbor ${HARBOR_VERSION}..."
        
        # 尝试多个下载源
        if ! wget -T 30 -t 3 $HARBOR_DOWNLOAD_URL; then
            log_warn "官方源下载失败，尝试镜像源..."
            wget -T 30 -t 3 "https://mirrors.tuna.tsinghua.edu.cn/github-release/goharbor/harbor/releases/download/${HARBOR_VERSION}/harbor-offline-installer-${HARBOR_VERSION}.tgz" || {
                log_error "Harbor下载失败"
                exit 1
            }
        fi
    fi
    
    # 解压安装包
    if [[ ! -d "harbor" ]]; then
        tar -xzf harbor-offline-installer-${HARBOR_VERSION}.tgz
    fi
    
    log_info "Harbor安装包准备完成"
}

# 生成SSL证书
generate_ssl_certificates() {
    log_step "生成SSL证书..."
    
    cd $WORK_DIR/certs
    
    if [[ -f "harbor.crt" ]]; then
        log_info "SSL证书已存在"
        return 0
    fi
    
    # 生成CA私钥
    openssl genrsa -out ca.key 4096
    
    # 生成CA证书
    openssl req -new -x509 -days 3650 -key ca.key -out ca.crt -subj "/C=CN/ST=Beijing/L=Beijing/O=Glowan/OU=IT/CN=Glowan-Harbor-CA"
    
    # 生成Harbor私钥
    openssl genrsa -out harbor.key 4096
    
    # 生成Harbor证书请求
    openssl req -new -key harbor.key -out harbor.csr -subj "/C=CN/ST=Beijing/L=Beijing/O=Glowan/OU=IT/CN=glowan.harbor.com"
    
    # 创建扩展配置
    cat > harbor.ext << EOF
[v3_ext]
authorityKeyIdentifier=keyid,issuer
basicConstraints=CA:FALSE
keyUsage = digitalSignature, nonRepudiation, keyEncipherment, dataEncipherment
subjectAltName = @alt_names

[alt_names]
DNS.1=glowan.harbor.com
DNS.2=harbor.local
DNS.3=harbor-master
DNS.4=harbor-slave1
DNS.5=harbor-slave2
DNS.6=localhost
IP.1=192.168.9.130
IP.2=192.168.9.131
IP.3=192.168.9.132
IP.4=192.168.9.133
IP.5=127.0.0.1
EOF
    
    # 签发Harbor证书
    openssl x509 -req -in harbor.csr -CA ca.crt -CAkey ca.key -CAcreateserial -out harbor.crt -days 3650 -extensions v3_ext -extfile harbor.ext
    
    # 设置权限
    chmod 600 *.key
    chmod 644 *.crt
    
    log_info "SSL证书生成完成 (域名: glowan.harbor.com)"
}

# 配置Harbor主节点
configure_harbor_master() {
    log_step "配置Harbor主节点..."
    
    local master_ip="192.168.9.131"
    
    # 复制Harbor到主节点
    scp -r $WORK_DIR/downloads/harbor root@$master_ip:/opt/
    scp -r $WORK_DIR/certs root@$master_ip:/opt/harbor/
    
    # 生成Harbor配置文件
    cat > $WORK_DIR/configs/harbor-master.yml << EOF
# Harbor主节点配置文件
hostname: glowan.harbor.com

http:
  port: 8080

https:
  port: 18443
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
  max_job_workers: 10
  job_loggers:
    - file
  logger_sweeper_duration: 1

notification:
  webhook_job_max_retry: 3
  webhook_job_http_client_timeout: 30

chart:
  absolute_url: disabled

metric:
  enabled: false
  port: 9090
  path: /metrics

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
  no_proxy: 127.0.0.1,localhost,.local,.internal,log,db,redis,nginx,core,portal,postgresql,registry,registryctl,trivy-adapter,trivy-adapter-vuln,jobservice,notary-server,notary-signer,chartmuseum

external_database:
  harbor:
    host: 192.168.9.131
    port: 5432
    db_name: harbor
    username: harbor
    password: HarborDB123
    ssl_mode: disable
    max_idle_conns: 2
    max_open_conns: 0
  notary_signer:
    host: 192.168.9.131
    port: 5432
    db_name: notary_signer
    username: harbor
    password: HarborDB123
    ssl_mode: disable
  notary_server:
    host: 192.168.9.131
    port: 5432
    db_name: notary_server
    username: harbor
    password: HarborDB123
    ssl_mode: disable

external_redis:
  host: 192.168.9.131:6379
  password: RedisHA123
  registry_db_index: 1
  jobservice_db_index: 2
  chartmuseum_db_index: 3
  trivy_db_index: 5
EOF
    
    # 传输配置文件
    scp $WORK_DIR/configs/harbor-master.yml root@$master_ip:/opt/harbor/harbor.yml
    
    # 在主节点上安装Harbor
    ssh -T root@$master_ip << 'EOF'
export TERM=${TERM:-xterm}
cd /opt/harbor

# 清理可能存在的容器
echo "清理已存在的容器..."
docker stop harbor-postgres harbor-redis 2>/dev/null || true
docker rm harbor-postgres harbor-redis 2>/dev/null || true

# 创建数据目录
mkdir -p /opt/harbor/data/{postgresql,redis}

# 配置PostgreSQL
echo "启动PostgreSQL容器..."
docker run -d --name harbor-postgres \
  --restart=unless-stopped \
  -p 5432:5432 \
  -e POSTGRES_USER=harbor \
  -e POSTGRES_PASSWORD=HarborDB123 \
  -e POSTGRES_DB=harbor \
  -v /opt/harbor/data/postgresql:/var/lib/postgresql/data \
  postgres:13

# 等待PostgreSQL启动
echo "等待PostgreSQL启动..."
sleep 30

# 检查PostgreSQL是否正常启动
until docker exec harbor-postgres pg_isready -U harbor; do
  echo "等待PostgreSQL启动..."
  sleep 5
done

# 创建数据库（如果不存在）
echo "创建Harbor数据库..."
docker exec harbor-postgres psql -U harbor -c "CREATE DATABASE notary_server;" 2>/dev/null || echo "notary_server数据库已存在"
docker exec harbor-postgres psql -U harbor -c "CREATE DATABASE notary_signer;" 2>/dev/null || echo "notary_signer数据库已存在"

# 配置Redis
echo "启动Redis容器..."
docker run -d --name harbor-redis \
  --restart=unless-stopped \
  -p 6379:6379 \
  -v /opt/harbor/data/redis:/data \
  redis:7 redis-server --requirepass RedisHA123

# 等待Redis启动
echo "等待Redis启动..."
sleep 10

# 创建SSL目录（避免SSL错误）
echo "创建SSL目录..."
mkdir -p /etc/harbor/ssl
if [[ -d "/opt/harbor/certs" ]]; then
    cp /opt/harbor/certs/* /etc/harbor/ssl/ 2>/dev/null || true
fi

# 生成Harbor配置文件
echo "生成Harbor配置文件..."
./prepare --with-trivy

# 修复jobservice配置文件 (确保配置完整正确)
echo "修复jobservice配置文件..."
cat > ./common/config/jobservice/config.yml << 'JOBSERVICE_CONFIG_EOF'
---
#Protocol used to serve
protocol: "http"

#Server listening port
port: 8080

#Worker pool
worker_pool:
  #Worker concurrency
  workers: 10
  backend: "redis"
  #Additional config if use 'redis' backend
  redis_pool:
    #redis://[arbitrary_username:password@]ipaddress:port/database_index
    redis_url: redis://:RedisHA123@192.168.9.131:6379/2?idle_timeout_seconds=30
    namespace: "harbor_job_service_namespace"
    idle_timeout_second: 3600

#Loggers for the running job
job_loggers:
  - name: "FILE"
    level: "INFO"
    settings:
      base_dir: "/var/log/jobs"
      filename: "job.log"
    sweeper:
      duration: 1
      settings:
        work_dir: "/var/log/jobs"

#Loggers for the job service
loggers:
  - name: "STD_OUTPUT"
    level: "INFO"
  - name: "FILE"
    level: "INFO"
    settings:
      base_dir: "/var/log/jobs"
      filename: "jobservice.log"
    sweeper:
      duration: 1
      settings:
        work_dir: "/var/log/jobs"

reaper:
  # the max time to wait for a task to finish, if unfinished after max_update_hours, the task will be mark as error, but the task will continue to run, default value is 24,
  max_update_hours: 24
  # the max time for execution in running state without new task created
  max_dangling_hours: 168

# the max size of job log returned by API, default is 10M
max_retrieve_size_mb: 10
JOBSERVICE_CONFIG_EOF

# 确保日志目录存在并有正确权限
mkdir -p /opt/harbor/data/job_logs
chmod 755 /opt/harbor/data/job_logs

# 启动Harbor服务
echo "启动Harbor服务..."
docker-compose up -d

# 等待Harbor完全启动
echo "等待Harbor服务启动..."
sleep 45

echo "Harbor主节点部署完成，检查最终状态..."
docker ps | grep harbor
EOF
    
    log_info "Harbor主节点配置完成"
}

# 配置Harbor从节点
configure_harbor_slaves() {
    log_step "配置Harbor从节点..."
    
    for node in "harbor-slave2"; do
        local node_ip=${NODES[$node]}
        log_info "配置节点: $node ($node_ip)"
        
        # 复制Harbor到从节点
        scp -r $WORK_DIR/downloads/harbor root@$node_ip:/opt/
        scp -r $WORK_DIR/certs root@$node_ip:/opt/harbor/
        
        # 生成从节点配置
        cat > $WORK_DIR/configs/harbor-$node.yml << EOF
# Harbor从节点配置文件
hostname: glowan.harbor.com

http:
  port: 8080

https:
  port: 18443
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
  max_job_workers: 5
  job_loggers:
    - file
  logger_sweeper_duration: 1

notification:
  webhook_job_max_retry: 3
  webhook_job_http_client_timeout: 30

chart:
  absolute_url: disabled

metric:
  enabled: false
  port: 9090
  path: /metrics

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
  no_proxy: 127.0.0.1,localhost,.local,.internal,log,db,redis,nginx,core,portal,postgresql,registry,registryctl,trivy-adapter,trivy-adapter-vuln,jobservice,notary-server,notary-signer,chartmuseum

external_database:
  harbor:
    host: 192.168.9.131
    port: 5432
    db_name: harbor
    username: harbor
    password: HarborDB123
    ssl_mode: disable
    max_idle_conns: 2
    max_open_conns: 0
  notary_signer:
    host: 192.168.9.131
    port: 5432
    db_name: notary_signer
    username: harbor
    password: HarborDB123
    ssl_mode: disable
  notary_server:
    host: 192.168.9.131
    port: 5432
    db_name: notary_server
    username: harbor
    password: HarborDB123
    ssl_mode: disable

external_redis:
  host: 192.168.9.131:6379
  password: RedisHA123
  registry_db_index: 1
  jobservice_db_index: 2
  chartmuseum_db_index: 3
  trivy_db_index: 5
EOF
        
        # 传输配置文件
        scp $WORK_DIR/configs/harbor-$node.yml root@$node_ip:/opt/harbor/harbor.yml
        
        # 在从节点上安装Harbor (移除已弃用的--with-chartmuseum参数)
        ssh -T root@$node_ip << 'EOF'
export TERM=${TERM:-xterm}
cd /opt/harbor

# 清理可能存在的Harbor容器
echo "清理已存在的Harbor容器..."
docker-compose down 2>/dev/null || true

# 创建SSL目录
mkdir -p /etc/harbor/ssl
if [[ -d "/opt/harbor/certs" ]]; then
    cp /opt/harbor/certs/* /etc/harbor/ssl/ 2>/dev/null || true
fi

echo "生成Harbor配置文件..."
./prepare --with-trivy

# 修复jobservice配置文件 (确保配置完整正确)
echo "修复从节点jobservice配置文件..."
cat > ./common/config/jobservice/config.yml << 'JOBSERVICE_CONFIG_EOF'
---
#Protocol used to serve
protocol: "http"

#Server listening port
port: 8080

#Worker pool
worker_pool:
  #Worker concurrency
  workers: 10
  backend: "redis"
  #Additional config if use 'redis' backend
  redis_pool:
    #redis://[arbitrary_username:password@]ipaddress:port/database_index
    redis_url: redis://:RedisHA123@192.168.9.131:6379/2?idle_timeout_seconds=30
    namespace: "harbor_job_service_namespace"
    idle_timeout_second: 3600

#Loggers for the running job
job_loggers:
  - name: "FILE"
    level: "INFO"
    settings:
      base_dir: "/var/log/jobs"
      filename: "job.log"
    sweeper:
      duration: 1
      settings:
        work_dir: "/var/log/jobs"

#Loggers for the job service
loggers:
  - name: "STD_OUTPUT"
    level: "INFO"
  - name: "FILE"
    level: "INFO"
    settings:
      base_dir: "/var/log/jobs"
      filename: "jobservice.log"
    sweeper:
      duration: 1
      settings:
        work_dir: "/var/log/jobs"

reaper:
  # the max time to wait for a task to finish, if unfinished after max_update_hours, the task will be mark as error, but the task will continue to run, default value is 24,
  max_update_hours: 24
  # the max time for execution in running state without new task created
  max_dangling_hours: 168

# the max size of job log returned by API, default is 10M
max_retrieve_size_mb: 10
JOBSERVICE_CONFIG_EOF

# 确保日志目录存在并有正确权限
mkdir -p /opt/harbor/data/job_logs
chmod 755 /opt/harbor/data/job_logs

# 启动Harbor服务
echo "启动Harbor服务..."
docker-compose up -d

# 等待Harbor服务启动
sleep 30

echo "从节点Harbor安装完成"
docker ps | grep harbor
EOF
        
        log_info "节点 $node 配置完成"
    done
}

# 配置Nginx负载均衡
configure_nginx_lb() {
    log_step "配置Nginx负载均衡到所有节点..."
    
    # 所有节点都需要nginx负载均衡
    local all_nodes=("192.168.9.131" "192.168.9.132" "192.168.9.133")
    
    # 创建Nginx配置
    cat > $WORK_DIR/configs/nginx-lb.conf << 'EOF'
upstream harbor_backend {
    least_conn;
    server 192.168.9.131:8080 max_fails=3 fail_timeout=30s weight=3;
    server 192.168.9.132:8080 max_fails=3 fail_timeout=30s weight=2;
    server 192.168.9.133:8080 max_fails=3 fail_timeout=30s weight=1;
}

upstream harbor_backend_ssl {
    least_conn;
    server 192.168.9.131:18443 max_fails=3 fail_timeout=30s weight=3;
    server 192.168.9.132:18443 max_fails=3 fail_timeout=30s weight=2;
    server 192.168.9.133:18443 max_fails=3 fail_timeout=30s weight=1;
}

server {
    listen 80;
    server_name glowan.harbor.com harbor.local harbor-vip;
    
    # 健康检查端点
    location /health {
        access_log off;
        return 200 "OK\n";
        add_header Content-Type text/plain;
    }
    
    # 代理到后端Harbor
    location / {
        proxy_pass http://harbor_backend;
        proxy_set_header Host $http_host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_buffering off;
        proxy_request_buffering off;
        client_max_body_size 0;
    }
}

server {
    listen 443 ssl http2;
    server_name glowan.harbor.com harbor.local harbor-vip;
    
    ssl_certificate /etc/nginx/certs/harbor.crt;
    ssl_certificate_key /etc/nginx/certs/harbor.key;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_ciphers ECDHE-RSA-AES128-GCM-SHA256:ECDHE-RSA-AES256-GCM-SHA384;
    ssl_prefer_server_ciphers off;
    
    # 健康检查端点
    location /health {
        access_log off;
        return 200 "OK\n";
        add_header Content-Type text/plain;
    }
    
    # 代理到后端Harbor
    location / {
        proxy_pass https://harbor_backend_ssl;
        proxy_set_header Host $http_host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_buffering off;
        proxy_request_buffering off;
        client_max_body_size 0;
        proxy_ssl_verify off;
    }
}
EOF
    
    # 在所有节点部署Nginx负载均衡器
    for lb_node in "${all_nodes[@]}"; do
        log_info "在节点 $lb_node 部署Nginx..."
        
        ssh -T root@$lb_node << 'EOF'
export TERM=${TERM:-xterm}

# 处理端口冲突 - 如果Harbor在此节点运行，停止Harbor容器以释放端口
if [[ -f "/opt/harbor/docker-compose.yml" ]]; then
    echo "检测到Harbor容器，停止Harbor以避免端口冲突..."
    cd /opt/harbor && docker-compose down 2>/dev/null || true
fi

# 安装Nginx
if ! command -v nginx >/dev/null; then
    echo "正在安装Nginx..."
    
    # 检查系统类型并安装nginx
    if command -v yum >/dev/null; then
        # CentOS/RHEL系统
        echo "检测到CentOS/RHEL系统，正在配置EPEL源..."
        
        # 安装EPEL源
        yum install -y epel-release 2>/dev/null || {
            echo "EPEL安装失败，尝试手动下载..."
            rpm -ivh https://dl.fedoraproject.org/pub/epel/epel-release-latest-7.noarch.rpm 2>/dev/null || true
        }
        
        # 清理缓存并安装nginx
        yum clean all
        yum makecache fast 2>/dev/null || yum makecache
        
        # 尝试安装nginx
        if ! yum install -y nginx; then
            echo "从EPEL安装nginx失败，尝试编译安装..."
            # 安装编译依赖
            yum groupinstall -y "Development Tools"
            yum install -y pcre-devel zlib-devel openssl-devel
            
            # 下载并编译nginx
            cd /tmp
            wget http://nginx.org/download/nginx-1.20.2.tar.gz
            tar -xzf nginx-1.20.2.tar.gz
            cd nginx-1.20.2
            
            ./configure --prefix=/etc/nginx \
                --sbin-path=/usr/sbin/nginx \
                --conf-path=/etc/nginx/nginx.conf \
                --error-log-path=/var/log/nginx/error.log \
                --http-log-path=/var/log/nginx/access.log \
                --pid-path=/var/run/nginx.pid \
                --lock-path=/var/run/nginx.lock \
                --with-http_ssl_module \
                --with-http_realip_module \
                --with-http_addition_module \
                --with-http_sub_module \
                --with-http_dav_module \
                --with-http_flv_module \
                --with-http_mp4_module \
                --with-http_gunzip_module \
                --with-http_gzip_static_module \
                --with-http_random_index_module \
                --with-http_secure_link_module \
                --with-http_stub_status_module \
                --with-http_auth_request_module \
                --with-threads \
                --with-stream \
                --with-stream_ssl_module \
                --with-file-aio \
                --with-http_v2_module
            
            make && make install
            
            # 创建nginx用户
            useradd -r -s /sbin/nologin nginx 2>/dev/null || true
            
            # 创建基础nginx配置文件
            cat > /etc/nginx/nginx.conf << 'NGINXCONF'
user nginx;
worker_processes auto;
error_log /var/log/nginx/error.log;
pid /var/run/nginx.pid;

include /usr/share/nginx/modules/*.conf;

events {
    worker_connections 1024;
}

http {
    log_format  main  '$remote_addr - $remote_user [$time_local] "$request" '
                      '$status $body_bytes_sent "$http_referer" '
                      '"$http_user_agent" "$http_x_forwarded_for"';

    access_log  /var/log/nginx/access.log  main;

    sendfile            on;
    tcp_nopush          on;
    tcp_nodelay         on;
    keepalive_timeout   65;
    types_hash_max_size 4096;

    include             /etc/nginx/mime.types;
    default_type        application/octet-stream;

    include /etc/nginx/conf.d/*.conf;

    server {
        listen       80 default_server;
        listen       [::]:80 default_server;
        server_name  _;
        root         /etc/nginx/html;

        location / {
            root   /etc/nginx/html;
            index  index.html index.htm;
        }

        error_page   500 502 503 504  /50x.html;
        location = /50x.html {
            root   /etc/nginx/html;
        }
    }
}
NGINXCONF

            # 创建mime.types文件
            cat > /etc/nginx/mime.types << 'MIMETYPES'
types {
    text/html                             html htm shtml;
    text/css                              css;
    text/xml                              xml;
    image/gif                             gif;
    image/jpeg                            jpeg jpg;
    application/javascript                js;
    application/atom+xml                  atom;
    application/rss+xml                   rss;

    text/mathml                           mml;
    text/plain                            txt;
    text/vnd.sun.j2me.app-descriptor      jad;
    text/vnd.wap.wml                      wml;
    text/x-component                      htc;

    image/png                             png;
    image/tiff                            tif tiff;
    image/vnd.wap.wbmp                    wbmp;
    image/x-icon                          ico;
    image/x-jng                           jng;
    image/x-ms-bmp                        bmp;
    image/svg+xml                         svg svgz;
    image/webp                            webp;

    application/font-woff                 woff;
    application/java-archive              jar war ear;
    application/json                      json;
    application/mac-binhex40              hqx;
    application/msword                    doc;
    application/pdf                       pdf;
    application/postscript                ps eps ai;
    application/rtf                       rtf;
    application/vnd.apple.mpegurl         m3u8;
    application/vnd.ms-excel              xls;
    application/vnd.ms-fontobject         eot;
    application/vnd.ms-powerpoint         ppt;
    application/vnd.wap.wmlc              wmlc;
    application/vnd.google-earth.kml+xml  kml;
    application/vnd.google-earth.kmz      kmz;
    application/x-7z-compressed           7z;
    application/x-cocoa                   cco;
    application/x-java-archive-diff       jardiff;
    application/x-java-jnlp-file          jnlp;
    application/x-makeself                run;
    application/x-perl                    pl pm;
    application/x-pilot                   prc pdb;
    application/x-rar-compressed          rar;
    application/x-redhat-package-manager  rpm;
    application/x-sea                     sea;
    application/x-shockwave-flash         swf;
    application/x-stuffit                 sit;
    application/x-tcl                     tcl tk;
    application/x-x509-ca-cert            der pem crt;
    application/x-xpinstall               xpi;
    application/xhtml+xml                 xhtml;
    application/xspf+xml                  xspf;
    application/zip                       zip;

    application/octet-stream              bin exe dll;
    application/octet-stream              deb;
    application/octet-stream              dmg;
    application/octet-stream              iso img;
    application/octet-stream              msi msp msm;

    application/vnd.openxmlformats-officedocument.wordprocessingml.document    docx;
    application/vnd.openxmlformats-officedocument.spreadsheetml.sheet          xlsx;
    application/vnd.openxmlformats-officedocument.presentationml.presentation  pptx;

    audio/midi                            mid midi kar;
    audio/mpeg                            mp3;
    audio/ogg                             ogg;
    audio/x-m4a                           m4a;
    audio/x-realaudio                     ra;

    video/3gpp                            3gpp 3gp;
    video/mp2t                            ts;
    video/mp4                             mp4;
    video/mpeg                            mpeg mpg;
    video/quicktime                       mov;
    video/webm                            webm;
    video/x-flv                           flv;
    video/x-m4v                           m4v;
    video/x-mng                           mng;
    video/x-ms-asf                        asx asf;
    video/x-ms-wmv                        wmv;
    video/x-msvideo                       avi;
}
MIMETYPES

            # 创建默认首页
            mkdir -p /etc/nginx/html
            cat > /etc/nginx/html/index.html << 'HTMLEOF'
<!DOCTYPE html>
<html>
<head>
    <title>Welcome to nginx!</title>
</head>
<body>
    <h1>Welcome to nginx!</h1>
    <p>If you see this page, the nginx web server is successfully installed and working.</p>
</body>
</html>
HTMLEOF

            # 设置正确的权限
            chown -R nginx:nginx /var/log/nginx /etc/nginx/html
            chmod -R 755 /etc/nginx
            
            # 创建systemd服务文件
            cat > /etc/systemd/system/nginx.service << 'NGINXEOF'
[Unit]
Description=The nginx HTTP and reverse proxy server
After=network.target remote-fs.target nss-lookup.target

[Service]
Type=forking
PIDFile=/var/run/nginx.pid
ExecStartPre=/usr/sbin/nginx -t
ExecStart=/usr/sbin/nginx
ExecReload=/bin/kill -s HUP $MAINPID
KillSignal=SIGQUIT
TimeoutStopSec=5
KillMode=process
PrivateTmp=true

[Install]
WantedBy=multi-user.target
NGINXEOF
            
            systemctl daemon-reload
        fi
        
    elif command -v apt-get >/dev/null; then
        # Ubuntu/Debian系统
        apt-get update
        apt-get install -y nginx
    else
        echo "不支持的系统类型"
        exit 1
    fi
fi

# 检查nginx是否安装成功
if ! command -v nginx >/dev/null; then
    echo "Nginx安装失败"
    exit 1
else
    echo "Nginx安装成功: $(nginx -v 2>&1)"
fi

# 创建配置目录
mkdir -p /etc/nginx/conf.d
mkdir -p /etc/nginx/certs

# 启用Nginx服务（开机自启动）
systemctl enable nginx
EOF
        
        # 传输Nginx配置和证书
        scp $WORK_DIR/configs/nginx-lb.conf root@$lb_node:/etc/nginx/conf.d/harbor.conf
        
        # 传输SSL证书（从多个可能位置尝试）
        if [[ -f "$WORK_DIR/certs/harbor.crt" ]]; then
            scp $WORK_DIR/certs/harbor.crt root@$lb_node:/etc/nginx/certs/
            scp $WORK_DIR/certs/harbor.key root@$lb_node:/etc/nginx/certs/
        else
            # 尝试从主节点复制证书
            ssh root@$lb_node "scp root@192.168.9.131:/opt/harbor/certs/harbor.crt /etc/nginx/certs/ 2>/dev/null || \
                               scp root@192.168.9.131:/data/harbor/secret/cert/harbor.crt /etc/nginx/certs/ 2>/dev/null || \
                               echo '警告: 无法找到SSL证书'"
            ssh root@$lb_node "scp root@192.168.9.131:/opt/harbor/certs/harbor.key /etc/nginx/certs/ 2>/dev/null || \
                               scp root@192.168.9.131:/data/harbor/secret/cert/harbor.key /etc/nginx/certs/ 2>/dev/null || \
                               echo '警告: 无法找到SSL密钥'"
        fi
        
        # 修改默认nginx配置，避免端口冲突
        ssh -T root@$lb_node << 'EOF'
# 备份原始nginx.conf
cp /etc/nginx/nginx.conf /etc/nginx/nginx.conf.bak 2>/dev/null || true

# 修改默认配置，注释掉默认的80端口监听
echo "修复nginx默认配置端口冲突..."
sed -i '/listen.*80.*default_server/s/^/#/' /etc/nginx/nginx.conf
sed -i '/listen.*\[::\]:80.*default_server/s/^/#/' /etc/nginx/nginx.conf

# 确保修改成功，检查是否还有未注释的80端口监听
if grep -q "listen.*80.*default_server" /etc/nginx/nginx.conf; then
    echo "警告: 仍有未注释的80端口监听，尝试更精确的替换..."
    sed -i 's/^[[:space:]]*listen[[:space:]]*80[[:space:]]*default_server[[:space:]]*;/#&/' /etc/nginx/nginx.conf
    sed -i 's/^[[:space:]]*listen[[:space:]]*\[::\]:80[[:space:]]*default_server[[:space:]]*;/#&/' /etc/nginx/nginx.conf
fi

# 测试配置文件语法
echo "测试nginx配置语法..."
if ! nginx -t; then
    echo "错误: nginx配置文件语法错误，恢复备份配置"
    cp /etc/nginx/nginx.conf.bak /etc/nginx/nginx.conf 2>/dev/null || true
    exit 1
fi

# 启动并启用Nginx（确保开机自启动）
echo "启动nginx服务..."
systemctl enable nginx
systemctl start nginx

# 等待nginx启动
sleep 3

# 检查nginx状态
systemctl status nginx --no-pager -l

# 测试/health端点
echo "测试nginx健康检查端点..."
if curl -f http://localhost/health >/dev/null 2>&1; then
    echo "✅ /health端点正常响应"
else
    echo "❌ /health端点无响应，检查配置..."
    nginx -t
    systemctl status nginx --no-pager -l
fi

# 重新启动Harbor容器（如果之前停止了）
if [[ -f "/opt/harbor/docker-compose.yml" ]]; then
    echo "重新启动Harbor容器..."
    cd /opt/harbor && docker-compose up -d
    echo "等待Harbor容器启动..."
    sleep 30
    echo "Harbor容器状态:"
    docker ps | grep harbor
fi
EOF
        
        log_info "节点 $lb_node Nginx配置完成"
    done
    
    log_info "所有节点Nginx负载均衡配置完成"
}

# 配置Keepalived
configure_keepalived() {
    log_step "配置Keepalived高可用..."
    
    local master_node="192.168.9.131"
    local backup_nodes=("192.168.9.132" "192.168.9.133")
    
    # 检测网卡接口名称
    local interface_name
    interface_name=$(ssh root@$master_node "ip route get 8.8.8.8 | awk 'NR==1 {print \$5}'")
    log_info "检测到网卡接口: $interface_name"
    
    # 主节点Keepalived配置 (高优先级 - 有Harbor服务)
    cat > $WORK_DIR/configs/keepalived-master.conf << EOF
! Configuration File for keepalived

global_defs {
   notification_email {
     admin@harbor.local
   }
   notification_email_from keepalived@harbor.local
   smtp_server localhost
   smtp_connect_timeout 30
   router_id HARBOR_HA_MASTER
   vrrp_skip_check_adv_addr
   # vrrp_strict  # 注释掉以避免iptables DROP规则阻止VIP访问
   vrrp_garp_interval 0
   vrrp_gna_interval 0
}

vrrp_script chk_nginx {
    script "/etc/keepalived/check_nginx.sh"
    interval 2
    weight -2
    fall 3
    rise 2
    timeout 2
}

vrrp_script chk_harbor {
    script "/etc/keepalived/check_harbor.sh"
    interval 5
    weight -2
    fall 3
    rise 2
    timeout 3
}

vrrp_instance VI_1 {
    state MASTER
    interface $interface_name
    virtual_router_id 51
    priority 150
    advert_int 1
    authentication {
        auth_type PASS
        auth_pass harbor123
    }
    virtual_ipaddress {
        192.168.9.130/24
    }
    track_script {
        chk_nginx
        chk_harbor
    }
    notify_master "/etc/keepalived/notify_master.sh"
    notify_backup "/etc/keepalived/notify_backup.sh"
    notify_fault "/etc/keepalived/notify_fault.sh"
}
EOF
    
    # 备用节点Keepalived配置
    for i in "${!backup_nodes[@]}"; do
        local backup_ip=${backup_nodes[$i]}
        local priority=$((140 - i * 10))
        
        cat > $WORK_DIR/configs/keepalived-backup-$((i+1)).conf << EOF
! Configuration File for keepalived

global_defs {
   notification_email {
     admin@harbor.local
   }
   notification_email_from keepalived@harbor.local
   smtp_server localhost
   smtp_connect_timeout 30
   router_id HARBOR_HA_BACKUP_$((i+1))
   vrrp_skip_check_adv_addr
   # vrrp_strict  # 注释掉以避免iptables DROP规则阻止VIP访问
   vrrp_garp_interval 0
   vrrp_gna_interval 0
}

vrrp_script chk_nginx {
    script "/etc/keepalived/check_nginx.sh"
    interval 2
    weight -2
    fall 3
    rise 2
    timeout 2
}

vrrp_script chk_harbor {
    script "/etc/keepalived/check_harbor.sh"
    interval 5
    weight -2
    fall 3
    rise 2
    timeout 3
}

vrrp_instance VI_1 {
    state BACKUP
    interface $interface_name
    virtual_router_id 51
    priority $priority
    advert_int 1
    authentication {
        auth_type PASS
        auth_pass harbor123
    }
    virtual_ipaddress {
        192.168.9.130/24
    }
    track_script {
        chk_nginx
        chk_harbor
    }
    notify_master "/etc/keepalived/notify_master.sh"
    notify_backup "/etc/keepalived/notify_backup.sh"
    notify_fault "/etc/keepalived/notify_fault.sh"
}
EOF
    done
    
    # 创建健康检查脚本
    # Nginx检查脚本（所有节点通用）
    cat > $WORK_DIR/configs/check_nginx.sh << 'EOF'
#!/bin/bash
# Nginx健康检查脚本

if pgrep nginx > /dev/null; then
    if curl -f http://localhost/health >/dev/null 2>&1; then
        exit 0
    fi
fi
exit 1
EOF
    
    # Harbor检查脚本 - 主节点版本（检查本地Harbor）
    cat > $WORK_DIR/configs/check_harbor_master.sh << 'EOF'
#!/bin/bash
# Harbor健康检查脚本 - 主节点

# 检查本地Harbor容器是否运行
if ! docker ps | grep harbor-core > /dev/null; then
    exit 1
fi

# 检查Harbor API是否响应
if curl -f -k https://localhost:18443/api/v2.0/systeminfo >/dev/null 2>&1; then
    exit 0
fi

# 如果HTTPS失败，尝试HTTP
if curl -f http://localhost:8080/api/v2.0/systeminfo >/dev/null 2>&1; then
    exit 0
fi

exit 1
EOF
    
    # Harbor检查脚本 - 备用节点版本（检查主节点Harbor）
    cat > $WORK_DIR/configs/check_harbor_backup.sh << 'EOF'
#!/bin/bash
# Harbor健康检查脚本 - 备用节点

# 检查主节点Harbor是否可达
if curl -f -k https://192.168.9.131:18443/api/v2.0/systeminfo >/dev/null 2>&1; then
    exit 0
fi

# 如果HTTPS失败，尝试HTTP
if curl -f http://192.168.9.131:8080/api/v2.0/systeminfo >/dev/null 2>&1; then
    exit 0
fi

exit 1
EOF
    
    # 创建通知脚本
    cat > $WORK_DIR/configs/notify_master.sh << 'EOF'
#!/bin/bash
echo "$(date): Harbor HA 切换为MASTER" >> /var/log/keepalived-transitions.log
EOF
    
    cat > $WORK_DIR/configs/notify_backup.sh << 'EOF'
#!/bin/bash
echo "$(date): Harbor HA 切换为BACKUP" >> /var/log/keepalived-transitions.log
EOF
    
    cat > $WORK_DIR/configs/notify_fault.sh << 'EOF'
#!/bin/bash
echo "$(date): Harbor HA 进入FAULT状态" >> /var/log/keepalived-transitions.log
EOF
    
    # 部署Keepalived到各节点
    local node_ips=("192.168.9.131" "192.168.9.132" "192.168.9.133")
    
    for i in "${!node_ips[@]}"; do
        local node_ip=${node_ips[$i]}
        
        # 安装Keepalived
        ssh root@$node_ip "yum install -y keepalived || apt-get install -y keepalived"
        
        # 传输配置文件
        if [[ $i -eq 0 ]]; then
            scp $WORK_DIR/configs/keepalived-master.conf root@$node_ip:/etc/keepalived/keepalived.conf
        else
            scp $WORK_DIR/configs/keepalived-backup-$i.conf root@$node_ip:/etc/keepalived/keepalived.conf
        fi
        
        # 传输脚本
        scp $WORK_DIR/configs/check_nginx.sh root@$node_ip:/etc/keepalived/
        scp $WORK_DIR/configs/notify_*.sh root@$node_ip:/etc/keepalived/
        
        # 根据节点类型传输对应的Harbor检查脚本
        if [[ $i -eq 0 ]]; then
            # 主节点使用master版本的Harbor检查脚本
            scp $WORK_DIR/configs/check_harbor_master.sh root@$node_ip:/etc/keepalived/check_harbor.sh
        else
            # 备用节点使用backup版本的Harbor检查脚本
            scp $WORK_DIR/configs/check_harbor_backup.sh root@$node_ip:/etc/keepalived/check_harbor.sh
        fi
        
        # 设置权限并启动
        ssh -T root@$node_ip << 'EOF'
export TERM=${TERM:-xterm}

# 设置脚本权限
chmod +x /etc/keepalived/*.sh

# 启用并启动keepalived（确保开机自启动）
echo "启用keepalived服务（开机自启动）..."
systemctl enable keepalived

echo "启动keepalived服务..."
systemctl start keepalived

# 等待keepalived启动
sleep 5

# 检查keepalived状态
echo "检查keepalived服务状态..."
systemctl status keepalived --no-pager -l

# 检查keepalived日志（最近几行）
echo "检查keepalived启动日志..."
journalctl -u keepalived --no-pager -n 5 --since "1 minute ago" || echo "暂无keepalived日志"

# 检查VIP是否分配
echo "检查VIP分配情况..."
ip addr show | grep 192.168.9.130 && echo "✅ VIP已分配到本节点" || echo "ℹ️ VIP未在本节点"
EOF
        
        log_info "节点 $node_ip Keepalived配置完成"
    done
}

# 创建管理脚本
create_management_scripts() {
    log_step "创建集群管理脚本..."
    
    # 集群状态检查脚本
    cat > $WORK_DIR/scripts/cluster-status.sh << 'EOF'
#!/bin/bash

# 设置TERM环境变量以避免tput错误
export TERM=${TERM:-xterm}

echo "Harbor HA 集群状态检查"
echo "======================="

# VIP状态
echo "1. VIP状态:"
ping -c 2 192.168.9.130 >/dev/null 2>&1 && echo "  ✅ VIP (192.168.9.130) 可达" || echo "  ❌ VIP 不可达"

# 各节点Harbor状态
NODES=("192.168.9.131:harbor-master" "192.168.9.132:harbor-slave1" "192.168.9.133:harbor-slave2")

echo
echo "2. Harbor服务状态:"
for node in "${NODES[@]}"; do
    ip=$(echo $node | cut -d: -f1)
    name=$(echo $node | cut -d: -f2)
    
    if curl -f -k https://$ip:18443/api/v2.0/systeminfo >/dev/null 2>&1; then
        echo "  ✅ $name ($ip) Harbor正常"
    else
        echo "  ❌ $name ($ip) Harbor异常"
    fi
done

# Keepalived状态
echo
echo "3. Keepalived状态:"
for node in "${NODES[@]}"; do
    ip=$(echo $node | cut -d: -f1)
    name=$(echo $node | cut -d: -f2)
    
    if ssh $ip "systemctl is-active keepalived" >/dev/null 2>&1; then
        # 检查是否为当前MASTER
        if ssh $ip "ip addr show | grep -q 192.168.9.130" 2>/dev/null; then
            echo "  🔥 $name ($ip) Keepalived (MASTER)"
        else
            echo "  ✅ $name ($ip) Keepalived (BACKUP)"
        fi
    else
        echo "  ❌ $name ($ip) Keepalived异常"
    fi
done

# 数据库状态
echo
echo "4. 数据库状态:"
if ssh 192.168.9.131 "docker exec harbor-postgres pg_isready -U harbor" >/dev/null 2>&1; then
    echo "  ✅ PostgreSQL 主库正常"
else
    echo "  ❌ PostgreSQL 主库异常"
fi

# Redis状态
echo
echo "5. Redis状态:"
if ssh 192.168.9.131 "docker exec harbor-redis redis-cli -a RedisHA123 ping" >/dev/null 2>&1; then
    echo "  ✅ Redis 正常"
else
    echo "  ❌ Redis 异常"
fi

echo
echo "集群检查完成！"
EOF
    
    chmod +x $WORK_DIR/scripts/cluster-status.sh
    
    # 复制管理脚本到所有节点
    for node_ip in "${NODES[@]}"; do
        scp -r $WORK_DIR/scripts root@$node_ip:/opt/harbor-scripts/
    done
    
    log_info "管理脚本创建完成"
}

# 验证部署
verify_deployment() {
    log_step "验证Harbor HA部署..."
    
    # 等待服务启动
    log_info "等待服务启动..."
    sleep 60
    
    # 检查所有节点的nginx和keepalived状态
    log_info "检查所有节点服务状态..."
    for node_name in "${!NODES[@]}"; do
        local node_ip=${NODES[$node_name]}
        log_info "检查节点 $node_name ($node_ip):"
        
        # 检查nginx状态
        if ssh root@$node_ip "systemctl is-active nginx >/dev/null 2>&1"; then
            log_info "  ✅ Nginx服务正常"
        else
            log_warn "  ❌ Nginx服务异常"
        fi
        
        # 检查keepalived状态
        if ssh root@$node_ip "systemctl is-active keepalived >/dev/null 2>&1"; then
            log_info "  ✅ Keepalived服务正常"
        else
            log_warn "  ❌ Keepalived服务异常"
        fi
        
        # 检查nginx健康端点
        if ssh root@$node_ip "curl -f http://localhost/health >/dev/null 2>&1"; then
            log_info "  ✅ Nginx健康检查正常"
        else
            log_warn "  ❌ Nginx健康检查失败"
        fi
        
        # 检查VIP分配
        if ssh root@$node_ip "ip addr show | grep 192.168.9.130 >/dev/null 2>&1"; then
            log_info "  ✅ VIP已分配到此节点"
        else
            log_info "  ℹ️ VIP未在此节点"
        fi
    done
    
    # 测试VIP访问
    log_info "测试VIP访问..."
    if curl -f -k https://glowan.harbor.com/api/v2.0/systeminfo >/dev/null 2>&1; then
        log_info "✅ VIP HTTPS访问正常"
    elif curl -f http://192.168.9.130/health >/dev/null 2>&1; then
        log_info "✅ VIP HTTP访问正常"
        log_warn "⚠️ HTTPS访问可能有问题，但HTTP正常"
    else
        log_warn "❌ VIP访问异常，检查iptables规则..."
        
        # 检查哪个节点持有VIP
        local vip_node=""
        for node_name in "${!NODES[@]}"; do
            local node_ip=${NODES[$node_name]}
            if ssh root@$node_ip "ip addr show | grep 192.168.9.130 >/dev/null 2>&1"; then
                vip_node=$node_ip
                log_info "VIP当前在节点: $node_name ($node_ip)"
                break
            fi
        done
        
        if [[ -n "$vip_node" ]]; then
            # 检查并修复VIP节点的iptables问题
            log_info "检查VIP节点的iptables规则..."
            ssh root@$vip_node "
                if iptables -L INPUT -n | grep -q 'match-set keepalived dst'; then
                    echo '发现iptables DROP规则，正在清理...'
                    iptables -D INPUT -m set --match-set keepalived dst -j DROP 2>/dev/null
                    ipset destroy keepalived 2>/dev/null
                    echo 'iptables规则已清理'
                fi
            "
            
            # 重新测试VIP访问
            sleep 3
            if curl -f http://192.168.9.130/health >/dev/null 2>&1; then
                log_info "✅ VIP访问修复成功"
            else
                log_warn "❌ VIP访问仍然异常"
            fi
        else
            log_warn "❌ 未找到VIP分配的节点"
        fi
    fi
    
    # 测试各节点
    for node_name in "${!NODES[@]}"; do
        local node_ip=${NODES[$node_name]}
        if curl -f -k https://$node_ip:18443/api/v2.0/systeminfo >/dev/null 2>&1; then
            log_info "✅ $node_name ($node_ip) 正常"
        else
            log_warn "❌ $node_name ($node_ip) 异常"
        fi
    done
    
    # 执行完整状态检查
    bash $WORK_DIR/scripts/cluster-status.sh
}

# 故障排除和自动修复
troubleshoot_and_fix() {
    log_step "执行故障排除和自动修复..."
    
    # 检查并修复所有节点的服务问题
    for node_name in "${!NODES[@]}"; do
        local node_ip=${NODES[$node_name]}
        log_info "检查并修复节点 $node_name ($node_ip)..."
        
        ssh -T root@$node_ip << 'EOF'
export TERM=${TERM:-xterm}

echo "=== 节点服务状态修复 ==="

# 修复nginx服务
if ! systemctl is-active nginx >/dev/null 2>&1; then
    echo "Nginx服务异常，尝试修复..."
    
    # 检查nginx配置
    if ! nginx -t; then
        echo "Nginx配置错误，恢复默认配置..."
        # 注释掉默认80端口监听
        sed -i '/listen.*80.*default_server/s/^/#/' /etc/nginx/nginx.conf
        sed -i '/listen.*\[::\]:80.*default_server/s/^/#/' /etc/nginx/nginx.conf
    fi
    
    # 重启nginx
    systemctl enable nginx
    systemctl restart nginx
    
    # 验证nginx状态
    if systemctl is-active nginx >/dev/null 2>&1; then
        echo "✅ Nginx修复成功"
        # 测试健康端点
        if curl -f http://localhost/health >/dev/null 2>&1; then
            echo "✅ Nginx健康检查正常"
        else
            echo "⚠️ Nginx健康检查仍有问题"
        fi
    else
        echo "❌ Nginx修复失败"
    fi
fi

# 修复keepalived服务
if ! systemctl is-active keepalived >/dev/null 2>&1; then
    echo "Keepalived服务异常，尝试修复..."
    
    # 检查网卡接口
    INTERFACE=$(ip route get 8.8.8.8 | awk 'NR==1 {print $5}')
    echo "当前网卡接口: $INTERFACE"
    
    # 修复keepalived配置中的网卡接口
    if grep -q "interface eth0" /etc/keepalived/keepalived.conf; then
        echo "修复keepalived网卡接口配置..."
        sed -i "s/interface eth0/interface $INTERFACE/g" /etc/keepalived/keepalived.conf
    fi
    
    # 重启keepalived
    systemctl enable keepalived
    systemctl restart keepalived
    sleep 5
    
    # 验证keepalived状态
    if systemctl is-active keepalived >/dev/null 2>&1; then
        echo "✅ Keepalived修复成功"
        # 检查VIP分配
        if ip addr show | grep 192.168.9.130 >/dev/null 2>&1; then
            echo "✅ VIP已分配到本节点"
        else
            echo "ℹ️ VIP未在本节点（正常）"
        fi
    else
        echo "❌ Keepalived修复失败"
        # 显示错误日志
        journalctl -u keepalived --no-pager -n 5
    fi
fi

# 检查Harbor容器（仅主节点）
if [[ -f "/opt/harbor/docker-compose.yml" ]]; then
    echo "检查Harbor容器状态..."
    if ! docker ps | grep harbor-core >/dev/null 2>&1; then
        echo "Harbor容器异常，尝试重启..."
        cd /opt/harbor && docker-compose down && docker-compose up -d
        sleep 30
        if docker ps | grep harbor-core >/dev/null 2>&1; then
            echo "✅ Harbor容器修复成功"
        else
            echo "❌ Harbor容器修复失败"
        fi
    fi
fi

# 检查并修复iptables问题（VIP访问被阻止）
echo "检查iptables规则..."
if iptables -L INPUT -n | grep -q "match-set keepalived dst"; then
    echo "发现keepalived iptables DROP规则，正在清理..."
    
    # 删除DROP规则
    iptables -D INPUT -m set --match-set keepalived dst -j DROP 2>/dev/null || echo "规则删除失败"
    
    # 清空ipset
    ipset destroy keepalived 2>/dev/null || echo "ipset清理失败"
    
    echo "✅ iptables规则已清理"
    
    # 测试VIP访问
    if ip addr show | grep 192.168.9.130 >/dev/null 2>&1; then
        echo "测试VIP访问..."
        if curl -f http://192.168.9.130/health >/dev/null 2>&1; then
            echo "✅ VIP访问修复成功"
        else
            echo "⚠️ VIP访问仍有问题"
        fi
    fi
else
    echo "✅ iptables规则正常"
fi

echo "节点修复完成"
EOF
        
        log_info "节点 $node_name 修复完成"
    done
    
    log_info "故障排除和修复完成"
}

# 主函数
main() {
    log_info "=========================================="
    log_info "Harbor HA 集群部署开始"
    log_info "版本: $HARBOR_VERSION"
    log_info "VIP: $VIP"
    log_info "=========================================="
    
    check_prerequisites
    cleanup_before_deploy
    prepare_workspace
    download_harbor
    generate_ssl_certificates
    configure_harbor_master
    sleep 30  # 等待主节点启动
    configure_harbor_slaves
    configure_nginx_lb
    configure_keepalived
    create_management_scripts
    verify_deployment
    
    # 如果发现问题，执行自动修复
    log_info "等待5秒后执行故障排除检查..."
    sleep 5
    troubleshoot_and_fix
    
    log_info "=========================================="
    log_info "🎉 Harbor HA 集群部署完成！"
    log_info ""
    log_info "访问信息:"
    log_info "  🌐 HTTP地址: http://glowan.harbor.com"
    log_info "  🔒 HTTPS地址: https://glowan.harbor.com"
    log_info "  👤 用户: admin"
    log_info "  🔑 密码: $HARBOR_ADMIN_PASSWORD"
    log_info ""
    log_info "管理命令:"
    log_info "  状态检查: bash $WORK_DIR/scripts/cluster-status.sh"
    log_info "  Docker登录: docker login glowan.harbor.com"
    log_info ""
    log_info "🛠️ 已内置自动修复功能:"
    log_info "  • nginx端口冲突自动修复"
    log_info "  • keepalived网卡接口自动适配"
    log_info "  • iptables DROP规则自动清理"
    log_info "  • VIP访问问题自动检测修复"
    log_info ""
    log_info "下一步: 运行 04-verify-cluster.sh 进行全面测试"
    log_info "=========================================="
}

# 执行主函数
main "$@"

