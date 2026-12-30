#!/bin/zsh
emulate -L zsh
set -eu
umask 077
root="${0:A:h}"
name='网易云真随机播放歌曲'
entry="$root/src/shuffle.pl"
if [[ "$entry" == "$HOME/"* ]]; then
  rel="${entry#"$HOME"/}"
  playcmd='/usr/bin/perl "$HOME"/'"${(q)rel}"' play'
else
  playcmd="/usr/bin/perl ${(q)entry} play"
fi
playcmd+=' </dev/null >/dev/null 2>&1 || true'

# An unsuccessful lookup must never be treated as an empty library.
if ! names="$(/usr/bin/shortcuts list)"; then
  print '无法读取快捷指令列表，已停止安装。请先打开「快捷指令」后重试。'
  exit 1
fi
for item in "${(@f)names}"; do
  if [[ "$item" == "$name" ]]; then
    print "已有「$name」，跳过安装，保留原指令。"
    print '如果项目已移动或旧指令仍指向旧脚本，请将其「运行 Shell 脚本」改为下面一行。'
    print -r -- "$playcmd"
    exit 0
  fi
done
if [[ -L "$root/data" || -L "$root/data/songs.json" || ! -s "$root/data/songs.json" ]]; then
  print '没有可用的 data/songs.json，请先运行「获取歌曲列表.command」。'
  exit 1
fi
if [[ ! -f "$entry" || ! -f "$root/src/play.plist" ]]; then
  print '缺少 src 中的文件，请完整解压项目。'
  exit 1
fi

print "准备添加「$name」。系统签名会将含脚本路径的快捷指令模板交给 Apple，不包含歌曲清单。"
print '按回车继续，输入 m 查看手动添加方法，其他输入退出。'
read -r choice
if [[ -z "$choice" ]]; then
  export TMPDIR="$root/data"
  work="$(/usr/bin/mktemp -d "$root/data/sign.XXXXXXXX")"
  unsigned="$work/unsigned.shortcut"
  signed="$work/$name.shortcut"
  if /usr/bin/plutil -convert binary1 -o "$unsigned" "$root/src/play.plist" &&
     /usr/bin/plutil -replace WFWorkflowActions.0.WFWorkflowActionParameters.Script -string "$playcmd" "$unsigned" &&
     /usr/bin/shortcuts sign --mode people-who-know-me --input "$unsigned" --output "$signed" &&
     /usr/bin/open "$signed"; then
    print '请在「快捷指令」窗口确认添加。'
    exit 0
  fi
  print '系统未能自动打开签名后的快捷指令。'
elif [[ "$choice" != m ]]; then
  exit 0
fi
print "手动新建「$name」，添加「运行 Shell 脚本」，选择 /bin/zsh，粘贴下面一行。"
print -r -- "$playcmd"
