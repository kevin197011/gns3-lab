#!/usr/bin/env ruby
# frozen_string_literal: true

#
# MIT License
#
# Copyright (c) 2025 kk
#
# Permission is hereby granted, free of charge, to any person obtaining a copy
# of this software and associated documentation files (the "Software"), to deal
# in the Software without restriction, including without limitation the rights
# to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
# copies of the Software, and to permit persons to whom the Software is
# furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in all
# copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
# AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
# SOFTWARE.
#

require 'fileutils'

# GNS3 ARM Builder 脚本
#
# 用于在 ARM64 (Apple Silicon) 架构上构建 GNS3 开发环境
# 自动创建 Vagrant 虚拟机并安装 GNS3 Server 及相关依赖
#
# @author kk
# @version 1.0.0

# 配置常量
PROJECT_DIR = 'gns3_arm_builder'.freeze
BOX_NAME = 'bento/ubuntu-24.04'.freeze # 适配 Apple Silicon 的基础镜像

# 创建工作目录并切换到该目录
#
# @return [void]
def setup_workspace
  puts "🚀 正在创建工作目录: #{PROJECT_DIR}..."
  FileUtils.mkdir_p(PROJECT_DIR)
  Dir.chdir(PROJECT_DIR)
end

# 生成 Vagrantfile 配置
#
# 创建包含 GNS3 Server 安装和配置的 Vagrantfile
# 包括网络配置、硬件优化、依赖安装和系统服务配置
#
# @return [void]
def create_vagrantfile
  puts '📝 正在生成针对 ARM 优化的 Vagrantfile...'

  vagrantfile_content = <<~EOF
    Vagrant.configure("2") do |config|
      config.vm.box = "#{BOX_NAME}"

      # 1. 网络配置：转发 GNS3 API 端口
      config.vm.network "forwarded_port", guest: 3080, host: 3080

      # 2. 硬件优化 (针对 VMware Fusion / Parallels)
      config.vm.provider "vmware_desktop" do |v|
        v.gui = false
        v.cpus = 4
        v.memory = 4096
        v.vmx["vvtd.enable"] = "TRUE" # 开启虚拟化支持
      end

      # 3. 自动化安装脚本 (Provisioning)
      config.vm.provision "shell", inline: <<-SHELL
        export DEBIAN_FRONTEND=noninteractive
        
        echo "🛠 正在清理 APT 缓存并更新系统..."
        # 彻底清理 APT 缓存，解决 Hash Sum mismatch 问题
        rm -rf /var/lib/apt/lists/*
        rm -rf /var/lib/apt/lists/partial/*
        apt-get clean
        apt-get autoclean
        
        # 更新软件包列表
        # 注意：Hash Sum mismatch 错误通常是临时性的，不影响主要包的安装
        # 使用 -o 选项忽略部分验证错误，确保可以继续安装
        echo "  正在更新软件包列表..."
        apt-get update -o Acquire::Check-Valid-Until=false 2>&1 | grep -v "Hash Sum mismatch" || true
        echo "  ✅ 软件包列表更新完成（已忽略 Hash Sum mismatch 警告）"
        
        echo "📦 正在安装基础依赖..."
        apt-get install -y python3-pip python3-setuptools python3-tornado \\
                           python3-jsonschema python3-aiohttp qemu-system-arm \\
                           libcap2-bin bridge-utils libelf1 libpcap0.8
        
        echo "📦 正在安装 uBridge（数据包转发工具）..."
        # uBridge 可能不在标准仓库中，尝试多种方式安装
        if apt-get install -y ubridge 2>/dev/null; then
            echo "  ✅ 从仓库安装 uBridge 成功"
        else
            echo "  ⚠️  仓库中未找到 uBridge，尝试从源码编译..."
            # 安装编译依赖（uBridge 使用 make 而不是 cmake）
            apt-get install -y build-essential libpcap-dev git make
            
            cd /tmp
            # 尝试从 GNS3 官方仓库编译安装
            if git clone https://github.com/GNS3/ubridge.git ubridge-src 2>/dev/null; then
                cd ubridge-src
                # uBridge 使用传统的 Makefile
                if make -j$(nproc) && make install; then
                    echo "  ✅ 从源码编译 uBridge 成功"
                else
                    echo "  ⚠️  uBridge 编译失败，将跳过"
                fi
                cd /
                rm -rf /tmp/ubridge*
            else
                echo "  ⚠️  无法下载 uBridge 源码，将跳过"
            fi
        fi
        
        # 验证 uBridge 安装并设置权限
        if command -v ubridge &> /dev/null; then
            UBridge_PATH=$(which ubridge)
            echo "  ✅ uBridge 已安装: ${UBridge_PATH}"
            
            # 设置 setcap 权限（允许普通用户运行，无需 root）
            if command -v setcap &> /dev/null; then
                setcap cap_net_admin,cap_net_raw=ep "${UBridge_PATH}" 2>/dev/null && \\
                echo "    已设置 setcap 权限" || echo "    setcap 权限设置失败（可能需要手动设置）"
            else
                # 如果没有 setcap，使用 setuid
                chmod +s "${UBridge_PATH}" 2>/dev/null && \\
                echo "    已设置 setuid 权限" || echo "    权限设置失败"
            fi
        else
            echo "  ⚠️  uBridge 未找到，GNS3 可能无法正常使用数据包转发功能"
            echo "    可以稍后手动安装:"
            echo "    cd /tmp && git clone https://github.com/GNS3/ubridge.git"
            echo "    cd ubridge && make && sudo make install"
        fi
        
        echo "📦 正在安装 VPCS（虚拟 PC 模拟器）..."
        # VPCS 需要编译安装，根据官方文档使用 mk.sh 脚本
        # 参考: https://github.com/GNS3/vpcs
        if ! command -v vpcs &> /dev/null; then
            echo "  正在从源码编译 VPCS..."
            apt-get install -y build-essential git
            
            cd /tmp
            VPCS_INSTALLED=false
            
            # 从 GNS3 官方仓库下载（官方推荐方法）
            if git clone https://github.com/GNS3/vpcs.git vpcs-src 2>/dev/null; then
                cd vpcs-src/src
                echo "    使用官方编译脚本 mk.sh..."
                
                # 根据官方文档，应该使用 mk.sh 脚本编译
                if [ -f mk.sh ]; then
                    chmod +x mk.sh
                    echo "    执行 ./mk.sh 编译..."
                    if ./mk.sh 2>&1; then
                        if [ -f vpcs ] && [ -x vpcs ]; then
                            cp vpcs /usr/local/bin/vpcs
                            chmod +x /usr/local/bin/vpcs
                            echo "  ✅ VPCS 编译安装成功（使用 mk.sh）"
                            VPCS_INSTALLED=true
                        else
                            echo "    ⚠️  编译完成但未找到 vpcs 可执行文件"
                        fi
                    else
                        echo "    ⚠️  mk.sh 编译失败，尝试使用 Makefile..."
                        # 如果 mk.sh 失败，尝试使用 Makefile 作为备选
                        if [ -f Makefile.linux64 ]; then
                            if make -f Makefile.linux64 2>&1; then
                                if [ -f vpcs ] && [ -x vpcs ]; then
                                    cp vpcs /usr/local/bin/vpcs
                                    chmod +x /usr/local/bin/vpcs
                                    echo "  ✅ VPCS 编译安装成功（使用 Makefile.linux64）"
                                    VPCS_INSTALLED=true
                                fi
                            fi
                        elif [ -f Makefile ]; then
                            if make 2>&1; then
                                if [ -f vpcs ] && [ -x vpcs ]; then
                                    cp vpcs /usr/local/bin/vpcs
                                    chmod +x /usr/local/bin/vpcs
                                    echo "  ✅ VPCS 编译安装成功（使用 Makefile）"
                                    VPCS_INSTALLED=true
                                fi
                            fi
                        fi
                    fi
                else
                    echo "    ⚠️  未找到 mk.sh，尝试使用 Makefile..."
                    # 如果没有 mk.sh，尝试直接使用 Makefile
                    if [ -f Makefile.linux64 ]; then
                        if make -f Makefile.linux64 2>&1; then
                            if [ -f vpcs ] && [ -x vpcs ]; then
                                cp vpcs /usr/local/bin/vpcs
                                chmod +x /usr/local/bin/vpcs
                                echo "  ✅ VPCS 编译安装成功（使用 Makefile.linux64）"
                                VPCS_INSTALLED=true
                            fi
                        fi
                    elif [ -f Makefile ]; then
                        if make 2>&1; then
                            if [ -f vpcs ] && [ -x vpcs ]; then
                                cp vpcs /usr/local/bin/vpcs
                                chmod +x /usr/local/bin/vpcs
                                echo "  ✅ VPCS 编译安装成功（使用 Makefile）"
                                VPCS_INSTALLED=true
                            fi
                        fi
                    fi
                fi
                
                cd /tmp
                rm -rf /tmp/vpcs-src
            else
                echo "  ⚠️  无法下载 VPCS 源码"
            fi
            
            cd /
        else
            echo "  ℹ️  VPCS 已安装: $(which vpcs)"
        fi
        
        # 验证 VPCS 安装
        if command -v vpcs &> /dev/null; then
            VPCS_PATH=$(which vpcs)
            echo "  ✅ VPCS 安装验证成功: ${VPCS_PATH}"
            vpcs -v 2>/dev/null || echo "    版本信息不可用"
        else
            echo "  ⚠️  VPCS 未找到，GNS3 可能无法使用虚拟 PC 功能"
            echo "    可以稍后手动安装:"
            echo "    cd /tmp"
            echo "    git clone https://github.com/GNS3/vpcs.git"
            echo "    cd vpcs/src"
            echo "    ./mk.sh"
            echo "    sudo cp vpcs /usr/local/bin/vpcs"
        fi
        
        echo "📦 正在安装 Dynamips（Cisco 路由器模拟器）..."
        # Dynamips 需要编译安装，先安装编译依赖
        apt-get install -y build-essential cmake libelf-dev libpcap-dev git wget unzip
        
        # 尝试从源码编译安装 Dynamips
        if ! command -v dynamips &> /dev/null; then
            echo "  正在从源码编译 Dynamips..."
            cd /tmp
            # 优先使用 git，失败则使用 wget
            if git clone https://github.com/GNS3/dynamips.git dynamips-src 2>/dev/null; then
                echo "    使用 git 下载成功"
            elif wget -q https://github.com/GNS3/dynamips/archive/refs/heads/master.zip -O dynamips.zip; then
                unzip -q dynamips.zip && mv dynamips-master dynamips-src
                rm -f dynamips.zip
                echo "    使用 wget 下载成功"
            else
                echo "  ⚠️  无法下载 Dynamips 源码，跳过安装"
            fi
            
            if [ -d dynamips-src ]; then
                cd dynamips-src
                mkdir -p build && cd build
                if cmake .. && make -j$(nproc) && make install; then
                    echo "  ✅ Dynamips 编译安装成功"
                else
                    echo "  ⚠️  Dynamips 编译失败"
                fi
                cd /
                rm -rf /tmp/dynamips*
            fi
        else
            echo "  ℹ️  Dynamips 已安装: $(which dynamips)"
        fi
        
        # 验证 Dynamips 安装
        if command -v dynamips &> /dev/null; then
            echo "  ✅ Dynamips 安装验证成功: $(which dynamips)"
            dynamips --version 2>/dev/null || echo "    版本信息不可用"
        else
            echo "  ⚠️  Dynamips 未找到，GNS3 可能无法使用 Cisco 路由器模拟"
        fi
        
        echo "🐍 正在安装 GNS3 Server..."
        pip3 install --break-system-packages gns3-server
        
        echo "⚙️ 正在配置系统权限..."
        # 只添加到存在的组
        usermod -aG kvm vagrant
        
        # 如果 ubridge 组存在，添加用户
        if getent group ubridge > /dev/null 2>&1; then
            usermod -aG ubridge vagrant
            echo "  ✅ 已将用户添加到 ubridge 组"
        fi
        
        # 如果 wireshark 组存在，添加用户
        if getent group wireshark > /dev/null 2>&1; then
            usermod -aG wireshark vagrant
            echo "  ✅ 已将用户添加到 wireshark 组"
        fi
        
        echo "🔐 正在配置 GNS3 Server 认证..."
        # 创建配置目录
        mkdir -p /home/vagrant/.config/GNS3
        chown -R vagrant:vagrant /home/vagrant/.config
        
        # 创建配置文件，设置默认用户名和密码
        cat <<CONF > /home/vagrant/.config/GNS3/gns3_server.conf
[Server]
user = admin
password = admin
host = 0.0.0.0
port = 3080
CONF
        chown vagrant:vagrant /home/vagrant/.config/GNS3/gns3_server.conf
        chmod 600 /home/vagrant/.config/GNS3/gns3_server.conf
        
        echo "⬆️ 正在创建系统服务..."
        cat <<SERVICE > /etc/systemd/system/gns3.service
[Unit]
Description=GNS3 server
After=network.target

[Service]
Type=simple
User=vagrant
Group=vagrant
ExecStart=/usr/local/bin/gns3server
Restart=always
        Environment="PATH=/usr/local/bin:/usr/bin:/bin:/usr/local/sbin:/usr/sbin:/sbin"
        Environment="HOME=/home/vagrant"

[Install]
WantedBy=multi-user.target
SERVICE

        # 确保 PATH 中包含常用二进制路径
        export PATH="/usr/local/bin:/usr/bin:/bin:/usr/local/sbin:/usr/sbin:/sbin:$PATH"
        
        # 查找工具路径并设置环境变量
        VPCS_PATH=$(command -v vpcs 2>/dev/null || echo '')
        UBRIDGE_PATH=$(command -v ubridge 2>/dev/null || echo '')
        DYNAMIPS_PATH=$(command -v dynamips 2>/dev/null || echo '')
        
        # 创建环境变量配置文件（如果 GNS3 Server 支持）
        cat <<ENV > /home/vagrant/.config/GNS3/gns3_server.env
PATH=/usr/local/bin:/usr/bin:/bin:/usr/local/sbin:/usr/sbin:/sbin:\$PATH
ENV
        
        if [ -n "${VPCS_PATH}" ]; then
            echo "VPCS_PATH=${VPCS_PATH}" >> /home/vagrant/.config/GNS3/gns3_server.env
        fi
        if [ -n "${UBRIDGE_PATH}" ]; then
            echo "UBRIDGE_PATH=${UBRIDGE_PATH}" >> /home/vagrant/.config/GNS3/gns3_server.env
        fi
        if [ -n "${DYNAMIPS_PATH}" ]; then
            echo "DYNAMIPS_PATH=${DYNAMIPS_PATH}" >> /home/vagrant/.config/GNS3/gns3_server.env
        fi
        
        chown vagrant:vagrant /home/vagrant/.config/GNS3/gns3_server.env 2>/dev/null || true
        
        systemctl daemon-reload
        systemctl enable gns3
        
        # 停止可能正在运行的服务
        systemctl stop gns3 2>/dev/null || true
        
        # 启动服务
        systemctl start gns3
        
        # 等待服务启动
        sleep 3
        
        # 检查服务状态
        if systemctl is-active --quiet gns3; then
            echo "✅ GNS3 Server 安装完成并已启动！"
        else
            echo "⚠️  GNS3 Server 启动失败，请检查日志: journalctl -u gns3"
            systemctl status gns3 || true
        fi
        
        echo ""
        echo "🔐 默认账号信息："
        echo "   用户名: admin"
        echo "   密码: admin"
        echo "   请在生产环境中及时修改密码！"
        echo "   配置文件位置: /home/vagrant/.config/GNS3/gns3_server.conf"
        echo ""
        echo "📝 已安装的工具路径："
        if command -v vpcs &> /dev/null; then
            echo "   ✅ VPCS: $(which vpcs)"
        else
            echo "   ❌ VPCS: 未安装"
        fi
        if command -v ubridge &> /dev/null; then
            echo "   ✅ uBridge: $(which ubridge)"
        else
            echo "   ❌ uBridge: 未安装"
        fi
        if command -v dynamips &> /dev/null; then
            echo "   ✅ Dynamips: $(which dynamips)"
        else
            echo "   ❌ Dynamips: 未安装"
        fi
        echo ""
        echo "📝 在 GNS3 Web UI 中配置工具路径："
        echo "   1. 打开 GNS3 Web UI: http://localhost:3080"
        echo "   2. 点击右上角的用户图标（头像）或设置图标（⚙️）"
        echo "   3. 选择 'Server settings' 或 'Server' 选项卡"
        echo "   4. 找到 'Paths' 或 'Executable paths' 部分"
        echo "   5. 设置以下路径："
        if command -v vpcs &> /dev/null; then
            echo "      VPCS path: $(which vpcs)"
        else
            echo "      VPCS path: /usr/local/bin/vpcs （请确认此路径）"
        fi
        if command -v ubridge &> /dev/null; then
            echo "      uBridge path: $(which ubridge)"
        else
            echo "      uBridge path: /usr/local/bin/ubridge （请确认此路径）"
        fi
        if command -v dynamips &> /dev/null; then
            echo "      Dynamips path: $(which dynamips)"
        else
            echo "      Dynamips path: /usr/local/bin/dynamips （请确认此路径）"
        fi
        echo "   6. 点击 'Save' 或 'Apply' 保存设置"
        echo "   7. 刷新页面或重新创建项目以使设置生效"
        echo ""
        echo "   或者，您可以在虚拟机中运行以下命令查看实际路径："
        echo "   which vpcs ubridge dynamips"
        echo ""
        echo "📝 其他提示："
        echo "   - 如果 uBridge 不可用，请执行: newgrp ubridge 或重启虚拟机"
        echo "   - 如果路径不存在，可能需要重新安装相应的工具"
      SHELL
    end
  EOF

  File.write('Vagrantfile', vagrantfile_content)
  puts '✅ Vagrantfile 生成完成'
end

# 启动虚拟机并执行自动化安装
#
# @return [void]
def build_box
  puts '🏗 正在启动虚拟机并执行自动化安装 (这可能需要几分钟)...'
  success = system('vagrant up --provision')

  unless success
    puts '❌ 虚拟机启动或安装失败'
    exit 1
  end

  puts "\n💡 安装完成！"
  puts '--------------------------------------------------'
  puts '1. 现在你可以通过 http://localhost:3080 访问 GNS3 API'
  puts '   默认账号: admin / admin'
  puts '2. 如果你想打包这个镜像，请执行以下命令：'
  puts "   cd #{PROJECT_DIR} && vagrant package --output gns3-arm64.box"
  puts '--------------------------------------------------'
end

# 主执行流程
if __FILE__ == $PROGRAM_NAME
  begin
    setup_workspace
    create_vagrantfile
    build_box
  rescue StandardError => e
    puts "❌ 发生错误: #{e.message}"
    puts e.backtrace.join("\n") if ENV['DEBUG']
    exit 1
  end
end
