#!/bin/bash

###############################################################################
# Harbor HA 一键启动脚本
# 作用: 超级简单的入口脚本，一条命令完成Harbor HA部署
# 使用: bash start.sh
###############################################################################

# 颜色输出
GREEN='\033[0;32m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

# 显示欢迎信息
echo -e "${CYAN}${BOLD}"
echo "🚀 Harbor 高可用集群一键部署"
echo "============================="
echo -e "${NC}"

# 检查当前目录
if [[ ! -f "deploy-master.sh" ]]; then
    echo -e "${GREEN}请确保在Harbor-HA-Project目录中运行此脚本${NC}"
    exit 1
fi

# 添加执行权限
chmod +x deploy-master.sh
chmod +x scripts/*.sh

echo -e "${BLUE}选择部署模式:${NC}"
echo "1. 🏠 本地部署 (192.168.9.131-133)"
echo "2. ☁️  云服务器部署"  
echo "3. 🤖 自动模式 (无需确认)"
echo "4. 📋 查看详细选项"
echo

read -p "请选择 [1-4]: " choice

case $choice in
    1)
        echo -e "${GREEN}开始本地部署...${NC}"
        ./deploy-master.sh
        ;;
    2)
        echo -e "${GREEN}请输入您的域名 (例如: harbor.example.com):${NC}"
        read -p "域名: " domain
        if [[ -n "$domain" ]]; then
            echo -e "${GREEN}开始云环境部署...${NC}"
            ./deploy-master.sh --cloud "$domain"
        else
            echo "域名不能为空！"
            exit 1
        fi
        ;;
    3)
        echo -e "${GREEN}开始自动部署...${NC}"
        ./deploy-master.sh --auto
        ;;
    4)
        ./deploy-master.sh --help
        ;;
    *)
        echo "无效选择，使用默认本地部署模式..."
        ./deploy-master.sh
        ;;
esac
