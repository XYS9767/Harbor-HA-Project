#!/bin/bash

###############################################################################
# Harbor HA 备份恢复脚本
# 作用: 备份和恢复Harbor集群数据
# 使用: bash backup-restore.sh [backup|restore] [backup-file]
###############################################################################

set -e

# 颜色输出
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# 配置
BACKUP_DIR="/opt/harbor-backup"
MASTER_IP="192.168.9.131"
BACKUP_DATE=$(date +%Y%m%d-%H%M%S)
BACKUP_FILE="harbor-backup-$BACKUP_DATE.tar.gz"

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

# 显示帮助信息
show_help() {
    echo "Harbor HA 备份恢复工具"
    echo
    echo "使用方法:"
    echo "  $0 backup                    # 创建备份"
    echo "  $0 restore <backup-file>     # 恢复备份"
    echo "  $0 list                      # 列出备份文件"
    echo "  $0 cleanup [days]            # 清理指定天数前的备份"
    echo
    echo "示例:"
    echo "  $0 backup"
    echo "  $0 restore harbor-backup-20240101-120000.tar.gz"
    echo "  $0 cleanup 7"
    echo
}

# 创建备份目录
prepare_backup_dir() {
    mkdir -p $BACKUP_DIR
    log_info "备份目录: $BACKUP_DIR"
}

# 检查主节点连接
check_master_connection() {
    if ! timeout 5 ssh -o ConnectTimeout=3 $MASTER_IP "echo 'OK'" >/dev/null 2>&1; then
        log_error "无法连接到主节点 $MASTER_IP"
        exit 1
    fi
    log_info "主节点连接正常"
}

# 备份数据库
backup_database() {
    log_step "备份PostgreSQL数据库..."
    
    local backup_sql_file="$BACKUP_DIR/postgresql-$BACKUP_DATE.sql"
    
    # 创建数据库备份
    ssh $MASTER_IP << EOF
# 创建备份目录
mkdir -p /tmp/harbor-backup

# 备份Harbor数据库
docker exec harbor-postgres pg_dump -U harbor -d harbor > /tmp/harbor-backup/harbor.sql

# 备份Notary数据库
docker exec harbor-postgres pg_dump -U harbor -d notary_server > /tmp/harbor-backup/notary_server.sql
docker exec harbor-postgres pg_dump -U harbor -d notary_signer > /tmp/harbor-backup/notary_signer.sql

# 压缩备份文件
cd /tmp/harbor-backup
tar -czf postgresql-backup.tar.gz *.sql
EOF
    
    # 下载备份文件
    scp $MASTER_IP:/tmp/harbor-backup/postgresql-backup.tar.gz $backup_sql_file
    
    # 清理远程临时文件
    ssh $MASTER_IP "rm -rf /tmp/harbor-backup"
    
    log_info "数据库备份完成: $backup_sql_file"
}

# 备份Redis数据
backup_redis() {
    log_step "备份Redis数据..."
    
    local backup_redis_file="$BACKUP_DIR/redis-$BACKUP_DATE.rdb"
    
    # 创建Redis备份
    ssh $MASTER_IP << EOF
# 触发Redis保存
docker exec harbor-redis redis-cli -a RedisHA123 BGSAVE

# 等待保存完成
sleep 5

# 复制RDB文件
docker cp harbor-redis:/data/dump.rdb /tmp/redis-backup.rdb
EOF
    
    # 下载备份文件
    scp $MASTER_IP:/tmp/redis-backup.rdb $backup_redis_file
    
    # 清理远程临时文件
    ssh $MASTER_IP "rm -f /tmp/redis-backup.rdb"
    
    log_info "Redis备份完成: $backup_redis_file"
}

# 备份Harbor配置
backup_config() {
    log_step "备份Harbor配置文件..."
    
    local backup_config_dir="$BACKUP_DIR/config-$BACKUP_DATE"
    mkdir -p $backup_config_dir
    
    # 从各节点收集配置
    local nodes=("192.168.9.131:master" "192.168.9.132:slave1" "192.168.9.133:slave2")
    
    for node in "${nodes[@]}"; do
        local ip=$(echo $node | cut -d: -f1)
        local name=$(echo $node | cut -d: -f2)
        
        log_info "备份节点 $name 配置..."
        
        # 创建节点配置目录
        mkdir -p $backup_config_dir/$name
        
        # 备份Harbor配置
        scp $ip:/opt/harbor/harbor.yml $backup_config_dir/$name/ 2>/dev/null || true
        scp $ip:/opt/harbor/docker-compose.yml $backup_config_dir/$name/ 2>/dev/null || true
        
        # 备份SSL证书
        scp -r $ip:/opt/harbor/certs $backup_config_dir/$name/ 2>/dev/null || true
        
        # 备份Nginx配置（slave2节点）
        if [[ "$name" == "slave2" ]]; then
            scp $ip:/etc/nginx/conf.d/harbor.conf $backup_config_dir/$name/ 2>/dev/null || true
        fi
        
        # 备份Keepalived配置
        scp $ip:/etc/keepalived/keepalived.conf $backup_config_dir/$name/ 2>/dev/null || true
    done
    
    log_info "配置备份完成: $backup_config_dir"
}

# 备份镜像数据
backup_registry_data() {
    log_step "备份镜像数据..."
    
    log_warn "镜像数据备份可能需要较长时间，取决于存储大小"
    read -p "是否继续备份镜像数据? (y/N): " -n 1 -r
    echo
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        log_info "跳过镜像数据备份"
        return 0
    fi
    
    local backup_registry_file="$BACKUP_DIR/registry-$BACKUP_DATE.tar.gz"
    
    # 备份镜像数据
    ssh $MASTER_IP << EOF
# 停止Harbor服务以确保数据一致性
cd /opt/harbor
docker-compose stop

# 压缩镜像数据
tar -czf /tmp/registry-backup.tar.gz -C /opt/harbor/data registry

# 重新启动Harbor服务
docker-compose up -d
EOF
    
    # 下载备份文件
    scp $MASTER_IP:/tmp/registry-backup.tar.gz $backup_registry_file
    
    # 清理远程临时文件
    ssh $MASTER_IP "rm -f /tmp/registry-backup.tar.gz"
    
    log_info "镜像数据备份完成: $backup_registry_file"
}

# 创建备份元数据
create_backup_metadata() {
    log_step "创建备份元数据..."
    
    local metadata_file="$BACKUP_DIR/backup-$BACKUP_DATE.info"
    
    cat > $metadata_file << EOF
Harbor HA 集群备份信息
===================

备份时间: $(date)
备份版本: Harbor HA Backup v1.0
主节点IP: $MASTER_IP

备份内容:
- PostgreSQL数据库 (harbor, notary_server, notary_signer)
- Redis缓存数据
- Harbor配置文件
- SSL证书
- Keepalived配置
- Nginx配置
$([ -f "$BACKUP_DIR/registry-$BACKUP_DATE.tar.gz" ] && echo "- 镜像仓库数据")

节点信息:
- harbor-master: 192.168.9.131
- harbor-slave1: 192.168.9.132  
- harbor-slave2: 192.168.9.133

恢复命令:
bash backup-restore.sh restore $BACKUP_FILE

生成时间: $(date)
EOF
    
    log_info "备份元数据: $metadata_file"
}

# 打包备份文件
package_backup() {
    log_step "打包备份文件..."
    
    cd $BACKUP_DIR
    
    # 创建备份包
    tar -czf $BACKUP_FILE \
        postgresql-$BACKUP_DATE.sql \
        redis-$BACKUP_DATE.rdb \
        config-$BACKUP_DATE/ \
        backup-$BACKUP_DATE.info \
        $([ -f "registry-$BACKUP_DATE.tar.gz" ] && echo "registry-$BACKUP_DATE.tar.gz")
    
    # 计算备份大小
    local backup_size=$(du -sh $BACKUP_FILE | awk '{print $1}')
    
    # 清理临时文件
    rm -f postgresql-$BACKUP_DATE.sql redis-$BACKUP_DATE.rdb backup-$BACKUP_DATE.info
    rm -rf config-$BACKUP_DATE/
    [ -f "registry-$BACKUP_DATE.tar.gz" ] && rm -f registry-$BACKUP_DATE.tar.gz
    
    log_info "备份完成: $BACKUP_DIR/$BACKUP_FILE ($backup_size)"
}

# 执行完整备份
perform_backup() {
    log_info "=========================================="
    log_info "开始Harbor HA集群备份"
    log_info "=========================================="
    
    prepare_backup_dir
    check_master_connection
    backup_database
    backup_redis
    backup_config
    backup_registry_data
    create_backup_metadata
    package_backup
    
    log_info "=========================================="
    log_info "🎉 备份完成！"
    log_info "备份文件: $BACKUP_DIR/$BACKUP_FILE"
    log_info "=========================================="
}

# 恢复数据库
restore_database() {
    local backup_file="$1"
    
    log_step "恢复PostgreSQL数据库..."
    
    # 解压备份到临时目录
    local temp_dir="/tmp/harbor-restore-$$"
    mkdir -p $temp_dir
    tar -xzf $backup_file -C $temp_dir
    
    # 上传数据库备份到主节点
    scp $temp_dir/postgresql-*.sql $MASTER_IP:/tmp/
    
    # 恢复数据库
    ssh $MASTER_IP << 'EOF'
# 停止Harbor服务
cd /opt/harbor
docker-compose stop

# 重新创建数据库
docker exec harbor-postgres dropdb -U harbor harbor --if-exists
docker exec harbor-postgres dropdb -U harbor notary_server --if-exists  
docker exec harbor-postgres dropdb -U harbor notary_signer --if-exists

docker exec harbor-postgres createdb -U harbor harbor
docker exec harbor-postgres createdb -U harbor notary_server
docker exec harbor-postgres createdb -U harbor notary_signer

# 恢复数据
docker exec -i harbor-postgres psql -U harbor -d harbor < /tmp/harbor.sql
docker exec -i harbor-postgres psql -U harbor -d notary_server < /tmp/notary_server.sql
docker exec -i harbor-postgres psql -U harbor -d notary_signer < /tmp/notary_signer.sql

# 清理临时文件
rm -f /tmp/*.sql

# 重启Harbor服务
docker-compose up -d
EOF
    
    # 清理本地临时目录
    rm -rf $temp_dir
    
    log_info "数据库恢复完成"
}

# 恢复Redis数据
restore_redis() {
    local backup_file="$1"
    
    log_step "恢复Redis数据..."
    
    # 解压备份到临时目录
    local temp_dir="/tmp/harbor-restore-$$"
    mkdir -p $temp_dir
    tar -xzf $backup_file -C $temp_dir
    
    # 上传Redis备份到主节点
    scp $temp_dir/redis-*.rdb $MASTER_IP:/tmp/redis-restore.rdb
    
    # 恢复Redis数据
    ssh $MASTER_IP << 'EOF'
# 停止Redis服务
docker stop harbor-redis

# 替换RDB文件
docker cp /tmp/redis-restore.rdb harbor-redis:/data/dump.rdb

# 重启Redis服务
docker start harbor-redis

# 清理临时文件
rm -f /tmp/redis-restore.rdb
EOF
    
    # 清理本地临时目录
    rm -rf $temp_dir
    
    log_info "Redis数据恢复完成"
}

# 恢复配置文件
restore_config() {
    local backup_file="$1"
    
    log_step "恢复配置文件..."
    
    # 解压备份到临时目录
    local temp_dir="/tmp/harbor-restore-$$"
    mkdir -p $temp_dir
    tar -xzf $backup_file -C $temp_dir
    
    # 恢复各节点配置
    local nodes=("192.168.9.131:master" "192.168.9.132:slave1" "192.168.9.133:slave2")
    
    for node in "${nodes[@]}"; do
        local ip=$(echo $node | cut -d: -f1)
        local name=$(echo $node | cut -d: -f2)
        local config_dir="$temp_dir/config-*/\$name"
        
        if [[ -d $config_dir ]]; then
            log_info "恢复节点 $name 配置..."
            
            # 恢复Harbor配置
            scp $config_dir/harbor.yml $ip:/opt/harbor/ 2>/dev/null || true
            
            # 恢复SSL证书
            scp -r $config_dir/certs $ip:/opt/harbor/ 2>/dev/null || true
            
            # 恢复Nginx配置（slave2节点）
            if [[ "$name" == "slave2" ]] && [[ -f "$config_dir/harbor.conf" ]]; then
                scp $config_dir/harbor.conf $ip:/etc/nginx/conf.d/ 2>/dev/null || true
                ssh $ip "systemctl reload nginx" 2>/dev/null || true
            fi
            
            # 恢复Keepalived配置
            if [[ -f "$config_dir/keepalived.conf" ]]; then
                scp $config_dir/keepalived.conf $ip:/etc/keepalived/ 2>/dev/null || true
                ssh $ip "systemctl restart keepalived" 2>/dev/null || true
            fi
        fi
    done
    
    # 清理本地临时目录
    rm -rf $temp_dir
    
    log_info "配置文件恢复完成"
}

# 执行恢复操作
perform_restore() {
    local backup_file="$1"
    
    if [[ ! -f "$backup_file" ]]; then
        log_error "备份文件不存在: $backup_file"
        exit 1
    fi
    
    log_info "=========================================="
    log_info "开始Harbor HA集群恢复"
    log_info "备份文件: $backup_file"
    log_info "=========================================="
    
    log_warn "恢复操作将覆盖现有数据，请确保已做好准备！"
    read -p "是否继续恢复? (y/N): " -n 1 -r
    echo
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        log_info "恢复操作已取消"
        exit 0
    fi
    
    check_master_connection
    restore_database "$backup_file"
    restore_redis "$backup_file"
    restore_config "$backup_file"
    
    log_info "=========================================="
    log_info "🎉 恢复完成！"
    log_info "请验证Harbor服务状态"
    log_info "=========================================="
}

# 列出备份文件
list_backups() {
    log_step "列出可用备份文件..."
    
    if [[ ! -d "$BACKUP_DIR" ]] || [[ -z "$(ls -A $BACKUP_DIR 2>/dev/null)" ]]; then
        log_warn "没有找到备份文件"
        return 0
    fi
    
    echo
    echo -e "${BLUE}可用备份文件:${NC}"
    echo "=================="
    
    for backup in $BACKUP_DIR/harbor-backup-*.tar.gz; do
        if [[ -f "$backup" ]]; then
            local size=$(du -sh "$backup" | awk '{print $1}')
            local date=$(basename "$backup" | sed 's/harbor-backup-//g' | sed 's/.tar.gz//g')
            local readable_date=$(echo $date | sed 's/-/ /g' | sed 's/\([0-9]\{8\}\)/\1 /g')
            
            echo -e "${GREEN}文件:${NC} $(basename $backup)"
            echo -e "${BLUE}大小:${NC} $size"
            echo -e "${BLUE}日期:${NC} $readable_date"
            echo "---"
        fi
    done
    echo
}

# 清理旧备份
cleanup_backups() {
    local days="${1:-7}"
    
    log_step "清理 $days 天前的备份文件..."
    
    if [[ ! -d "$BACKUP_DIR" ]]; then
        log_info "备份目录不存在，无需清理"
        return 0
    fi
    
    local deleted_count=0
    
    # 查找并删除旧备份
    while IFS= read -r -d '' backup; do
        if [[ -f "$backup" ]]; then
            ((deleted_count++))
            local size=$(du -sh "$backup" | awk '{print $1}')
            log_info "删除备份: $(basename $backup) ($size)"
            rm -f "$backup"
        fi
    done < <(find $BACKUP_DIR -name "harbor-backup-*.tar.gz" -mtime +$days -print0 2>/dev/null)
    
    if [[ $deleted_count -eq 0 ]]; then
        log_info "没有找到需要清理的备份文件"
    else
        log_info "已清理 $deleted_count 个备份文件"
    fi
}

# 主函数
main() {
    case "$1" in
        backup)
            perform_backup
            ;;
        restore)
            if [[ -z "$2" ]]; then
                log_error "请指定备份文件"
                show_help
                exit 1
            fi
            perform_restore "$2"
            ;;
        list)
            list_backups
            ;;
        cleanup)
            cleanup_backups "$2"
            ;;
        *)
            show_help
            exit 1
            ;;
    esac
}

# 执行主函数
main "$@"
