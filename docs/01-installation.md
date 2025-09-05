# Harbor高可用集群安装部署指南

## 📋 概述

本文档详细介绍如何在3个节点上部署Harbor高可用集群，实现企业级镜像仓库的高可用、高性能和数据安全。

## 🎯 部署架构

### 节点规划

| 节点 | IP地址 | 角色 | 服务组件 |
|------|--------|------|----------|
| harbor-master | 192.168.9.131 | 主节点 | Harbor + PostgreSQL主库 + Redis主库 + Keepalived |
| harbor-slave1 | 192.168.9.132 | 从节点 | Harbor + PostgreSQL从库 + Redis从库 + Keepalived |
| harbor-slave2 | 192.168.9.133 | 从节点 | Harbor + Nginx LB + Keepalived |
| harbor-vip | 192.168.9.130 | 虚拟IP | Keepalived VIP (对外访问入口) |

### 服务端口规划

| 服务 | 端口 | 说明 |
|------|------|------|
| Harbor HTTP | 80 | Web UI和API |
| Harbor HTTPS | 443 | 安全Web UI和API |
| PostgreSQL | 5432 | 数据库服务 |
| Redis | 6379 | 缓存服务 |
| Docker Registry | 5000 | 镜像仓库API |

## 🚀 快速部署

### 准备阶段

#### 1. 环境要求

**硬件要求：**
- CPU: 每节点至少2核，推荐4核
- 内存: 每节点至少4GB，推荐8GB
- 存储: 每节点至少50GB，推荐100GB SSD
- 网络: 1Gbps内网，节点间延迟<10ms

**软件要求：**
- 操作系统: CentOS 7+ / Ubuntu 18.04+
- Docker: 20.10+
- Docker Compose: 2.0+
- 网络: 节点间22端口互通

#### 2. 系统初始化

在所有节点执行环境准备：

```bash
# 下载项目
git clone <项目地址>
cd Harbor-HA-Project

# 设置执行权限
chmod +x scripts/*.sh

# 环境准备 (在每个节点执行)
sudo bash scripts/01-prepare-env.sh
```

**脚本功能：**
- ✅ 安装Docker和Docker Compose
- ✅ 配置系统参数和防火墙
- ✅ 安装基础软件包
- ✅ 优化系统性能
- ✅ 创建必要目录

#### 3. SSH免密配置

选择一个节点作为部署节点（建议master节点），配置SSH免密登录：

```bash
# 配置SSH免密登录
bash scripts/02-setup-ssh.sh
```

**配置过程：**
1. 生成SSH密钥对
2. 分发公钥到所有节点
3. 验证免密登录
4. 创建SSH管理脚本

### 部署阶段

#### 4. 一键部署集群

在部署节点执行：

```bash
# 一键部署Harbor HA集群
sudo bash scripts/03-deploy-all.sh
```

**部署流程：**
1. ✅ 下载Harbor安装包
2. ✅ 生成SSL证书
3. ✅ 配置Harbor主节点
4. ✅ 配置Harbor从节点
5. ✅ 配置Nginx负载均衡
6. ✅ 配置Keepalived高可用
7. ✅ 启动所有服务

**预计部署时间：** 15-30分钟（取决于网络速度）

#### 5. 验证部署

```bash
# 全面测试集群功能
bash scripts/04-verify-cluster.sh
```

**测试内容：**
- 基础连通性测试
- Harbor服务状态
- 高可用切换测试
- 负载均衡测试
- 镜像推拉测试
- 并发性能测试
- API功能测试
- 数据一致性测试

## 🔧 详细配置说明

### Harbor配置

#### 主节点配置 (harbor-master)

```yaml
# /opt/harbor/harbor.yml
hostname: harbor.local

# HTTP设置
http:
  port: 80

# HTTPS设置  
https:
  port: 443
  certificate: /opt/harbor/certs/harbor.crt
  private_key: /opt/harbor/certs/harbor.key

# 管理员密码
harbor_admin_password: Harbor12345

# 外部数据库配置
external_database:
  harbor:
    host: localhost
    port: 5432
    db_name: harbor
    username: harbor
    password: HarborDB123

# 外部Redis配置
external_redis:
  host: localhost:6379
  password: RedisHA123
```

#### 从节点配置 (harbor-slave1/2)

```yaml
# 主要差异：数据库和Redis指向主节点
external_database:
  harbor:
    host: 192.168.9.131  # 指向主节点
    
external_redis:
  host: 192.168.9.131:6379  # 指向主节点
```

### PostgreSQL高可用配置

#### 主库配置

```sql
-- postgresql.conf
wal_level = replica
max_wal_senders = 3
wal_keep_segments = 64
archive_mode = on
archive_command = 'cp %p /archive/%f'

-- pg_hba.conf
host replication harbor 192.168.9.132/32 md5
host replication harbor 192.168.9.133/32 md5
```

#### 从库配置

```sql
-- recovery.conf
standby_mode = 'on'
primary_conninfo = 'host=192.168.9.131 port=5432 user=harbor password=HarborDB123'
trigger_file = '/tmp/postgresql.trigger'
```

### Redis Sentinel配置

```conf
# sentinel.conf
port 26379
sentinel monitor harbor-master 192.168.9.131 6379 2
sentinel down-after-milliseconds harbor-master 5000
sentinel failover-timeout harbor-master 10000
sentinel parallel-syncs harbor-master 1
```

### Nginx负载均衡配置

```nginx
# /etc/nginx/conf.d/harbor.conf
upstream harbor_backend {
    least_conn;
    server 192.168.9.131:80 weight=3 max_fails=3 fail_timeout=30s;
    server 192.168.9.132:80 weight=2 max_fails=3 fail_timeout=30s;
    server 192.168.9.133:80 weight=1 max_fails=3 fail_timeout=30s;
}

server {
    listen 80;
    server_name harbor.local;
    
    location / {
        proxy_pass http://harbor_backend;
        proxy_set_header Host $http_host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        client_max_body_size 0;
    }
}
```

### Keepalived配置

#### 主节点配置

```conf
# /etc/keepalived/keepalived.conf
vrrp_instance VI_1 {
    state MASTER
    interface eth0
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
}
```

#### 从节点配置

```conf
# 主要差异：state为BACKUP，priority较低
vrrp_instance VI_1 {
    state BACKUP
    priority 140  # 从节点优先级依次递减
    # 其他配置相同
}
```

## 🔐 SSL证书配置

### 自签名证书生成

```bash
# 生成CA私钥和证书
openssl genrsa -out ca.key 4096
openssl req -new -x509 -days 3650 -key ca.key -out ca.crt

# 生成Harbor私钥和证书
openssl genrsa -out harbor.key 4096
openssl req -new -key harbor.key -out harbor.csr
openssl x509 -req -in harbor.csr -CA ca.crt -CAkey ca.key -out harbor.crt -days 3650
```

### Let's Encrypt证书

```bash
# 安装certbot
yum install -y certbot

# 申请证书
certbot certonly --standalone -d harbor.yourdomain.com

# 配置自动续期
echo "0 3 * * * root certbot renew --quiet" >> /etc/crontab
```

## 🌐 公网部署配置

### 域名和DNS配置

1. **申请域名**: 如 `harbor.yourdomain.com`
2. **配置DNS**: A记录指向VIP或负载均衡器
3. **SSL证书**: 使用Let's Encrypt或购买商业证书

### 安全加固

```bash
# 防火墙配置
firewall-cmd --permanent --add-port=80/tcp
firewall-cmd --permanent --add-port=443/tcp
firewall-cmd --reload

# 禁用不必要端口
firewall-cmd --permanent --remove-port=5432/tcp  # PostgreSQL
firewall-cmd --permanent --remove-port=6379/tcp  # Redis
```

### CDN加速配置

```nginx
# Nginx CDN配置
location ~* \.(jpg|jpeg|png|gif|ico|css|js)$ {
    expires 1y;
    add_header Cache-Control "public, immutable";
    add_header CDN-Cache-Control "max-age=31536000";
}
```

## 📊 性能优化

### Docker配置优化

```json
{
  "registry-mirrors": [
    "https://docker.mirrors.ustc.edu.cn"
  ],
  "max-concurrent-downloads": 10,
  "max-concurrent-uploads": 5,
  "storage-driver": "overlay2",
  "log-opts": {
    "max-size": "100m",
    "max-file": "3"
  }
}
```

### 系统参数优化

```bash
# /etc/sysctl.d/harbor.conf
net.core.somaxconn = 65535
net.ipv4.tcp_max_syn_backlog = 65535
net.core.netdev_max_backlog = 32768
vm.max_map_count = 262144
fs.file-max = 1000000
```

### Harbor参数优化

```yaml
# harbor.yml优化配置
jobservice:
  max_job_workers: 50

database:
  max_idle_conns: 100
  max_open_conns: 900

proxy:
  http_proxy: ""
  https_proxy: ""
  no_proxy: "127.0.0.1,localhost,.local,.internal"
```

## 🔍 监控配置

### Prometheus监控

```yaml
# prometheus.yml
scrape_configs:
  - job_name: 'harbor'
    static_configs:
      - targets: ['192.168.9.131:8080', '192.168.9.132:8080', '192.168.9.133:8080']
    metrics_path: '/api/v2.0/metrics'
    basic_auth:
      username: 'admin'
      password: 'Harbor12345'
```

### Grafana仪表板

```json
{
  "dashboard": {
    "title": "Harbor HA 集群监控",
    "panels": [
      {
        "title": "镜像推拉统计",
        "type": "graph",
        "targets": [
          {
            "expr": "harbor_project_pull_count_total"
          }
        ]
      }
    ]
  }
}
```

## 🚨 故障排查

### 常见问题

#### 1. VIP无法访问

```bash
# 检查Keepalived状态
systemctl status keepalived

# 检查VIP绑定
ip addr show | grep 192.168.9.130

# 查看日志
journalctl -u keepalived -f
```

#### 2. Harbor服务异常

```bash
# 检查容器状态
docker ps | grep harbor

# 查看Harbor日志
docker-compose -f /opt/harbor/docker-compose.yml logs

# 重启Harbor
cd /opt/harbor && docker-compose down && docker-compose up -d
```

#### 3. 数据库连接失败

```bash
# 检查PostgreSQL状态
docker exec harbor-postgres pg_isready -U harbor

# 测试数据库连接
psql -h 192.168.9.131 -U harbor -d harbor

# 检查主从同步
docker exec harbor-postgres psql -U harbor -c "SELECT * FROM pg_stat_replication;"
```

### 日志收集脚本

```bash
#!/bin/bash
# collect-logs.sh

LOG_DIR="/tmp/harbor-logs-$(date +%Y%m%d-%H%M%S)"
mkdir -p $LOG_DIR

# 收集系统日志
journalctl -u keepalived > $LOG_DIR/keepalived.log
journalctl -u nginx > $LOG_DIR/nginx.log
journalctl -u docker > $LOG_DIR/docker.log

# 收集Harbor日志
docker-compose -f /opt/harbor/docker-compose.yml logs > $LOG_DIR/harbor.log

# 收集配置文件
cp -r /opt/harbor/harbor.yml $LOG_DIR/
cp -r /etc/keepalived/keepalived.conf $LOG_DIR/
cp -r /etc/nginx/conf.d/harbor.conf $LOG_DIR/

tar -czf $LOG_DIR.tar.gz $LOG_DIR
echo "日志已收集到: $LOG_DIR.tar.gz"
```

## 📋 维护操作

### 日常维护命令

```bash
# 查看集群状态
bash /opt/harbor-scripts/cluster-status.sh

# 备份数据
bash /opt/harbor-scripts/backup.sh

# 更新Harbor
bash /opt/harbor-scripts/update-harbor.sh

# 证书续期
bash /opt/harbor-scripts/renew-cert.sh
```

### 扩容操作

```bash
# 添加新节点
bash scripts/add-node.sh <new-node-ip>

# 移除节点
bash scripts/remove-node.sh <node-ip>
```

### 备份恢复

```bash
# 完整备份
bash scripts/full-backup.sh

# 恢复备份
bash scripts/restore-backup.sh <backup-file>
```

## 🎯 部署检查清单

### 部署前检查

- [ ] 服务器规格满足要求
- [ ] 网络连通性正常
- [ ] DNS解析配置正确
- [ ] 防火墙端口开放
- [ ] 时间同步正常

### 部署后验证

- [ ] VIP可以正常访问
- [ ] 所有节点Harbor服务正常
- [ ] 高可用切换正常
- [ ] 镜像推拉功能正常
- [ ] API接口响应正常
- [ ] 监控指标收集正常

### 性能验证

- [ ] 并发推拉测试通过
- [ ] 响应时间满足要求
- [ ] 资源使用率正常
- [ ] 负载均衡分发正常

恭喜！您已成功部署Harbor高可用集群。如有问题，请参考故障排查章节或联系技术支持。
