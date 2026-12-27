#!/bin/bash
# 用法：改成你自己的仓库地址后运行
#   bash 推送到GitHub.sh
set -e
REPO="git@github.com:你的用户名/restful.git"   # ← 换成你的仓库地址

if [ ! -d .git ]; then
  git init
  git checkout -b main
fi
git add -A
git commit -m "XJY 地面站 iOS：UIKit 版（FYD 图传 + GoPro HLS 双内核 + MAVLink UDP/TCP + 横竖屏 + 地图缩放）" || true
git branch -M main
git remote remove origin 2>/dev/null || true
git remote add origin "$REPO"
git push -u origin main
echo "推送完成：$REPO"
