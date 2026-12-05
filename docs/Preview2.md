# MySSH 3.0 Preview 2 验收

应用标识 com.huangenxu.myssh.preview，版本 3.0，构建号 12。沿用 Preview 1 的签名团队、应用标识和钥匙串访问组覆盖安装。正式版 2.1 使用自己的应用标识。

## 下载与校验

完整包解压一次得到 IPA 和 SHA256SUMS.txt。备用分卷分别下载后，各自解压到同一空目录，保留 MySSH30p2.partaa、partab 等原名。在有 shasum 的终端执行以下命令，第一项校验使用完整包附带的 PARTS.sha256。分卷合并必须保持字母顺序。

```sh
cat MySSH30p2.part?? > MySSH-3.0-preview2-unsigned.ipa
shasum -a 256 MySSH-3.0-preview2-unsigned.ipa
unzip -tq MySSH-3.0-preview2-unsigned.ipa
```

与构建日志中原始 IPA 的散列或 SHA256SUMS.txt 比对。签名会改变散列，应先校验后签名。

## 真机顺序

1. 在 Preview 1 创建测试文件及测试服务器，记下路径及字体。覆盖安装后检查它们仍在。另用空容器或第二台设备验收首次安装。
2. 本地页面轻点终端输入 pwd，点“收起键盘”，依次切换三个菜单。键盘显示时也可点左上角“服务器”。切回本地检查输入、目录和滚动历史。
3. 在 Python 中执行 x=41，切换两次页面，再执行 x+1，期望 42。分别测试软硬键盘、中文组合输入、英文、表情及旋转。Vim 插入中文并保存，再打开核对文件。
4. 在空提示符粘贴 pwd 一次再回车；连续粘贴两次时应显示 pwdpwd。分别测试系统编辑菜单、键盘粘贴及工具栏。粘贴两行 echo 命令，检查确认及取消，分别在 Shell 与启用 bracketed paste 的程序复测。
5. 输出超过一屏，执行 clear。重新唤起、收起键盘、旋转、切页、调整字号；观察旧内容是否异常回到可见区域，手动上滚检查历史。执行 stty size 对照横竖屏及字号，检查 Vim 最后一列、换行、光标。
6. 将 Integration/runtime-smoke.py 保存至 Documents，执行 python3 ~/Documents/runtime-smoke.py。检查 preview2-runtime.json 中 ok 为 true，以及可打开的 preview2-test.png。
7. 验证文件和运行时：
   ```sh
   cd ~/Documents
   mkdir -p preview2-check
   cd preview2-check
   printf 'MySSH 本地文件\n' > note.txt
   cat note.txt
   python3 -c "from pathlib import Path; assert Path('note.txt').read_text() == 'MySSH 本地文件\\n'"
   node -p '6*7'
   npm --version
   perl -e 'print 6*7'
   curl -I https://www.apple.com
   ```
8. 选两台授权测试服务器，核对独立凭据、主机指纹、多会话切换、快捷命令、断网重连和设置持久化。另在本地使用 ssh 登录授权服务器，单独记录结果。第三方签名缺少 App Group/iCloud 时检查本地文件及提示。
9. 回退前备份 Documents、主机配置及必要凭据。可用同标识同签名的 Preview 1 原包回退（签名工具须支持降构建号）。卸载会移除容器。源码回退应在指定开发分支追加 revert，保留提交历史。

## 审计边界

Preview 1 原包 SHA-256 为 11510c0f5a431df86ad1457f024143fdb64d98b95135a42d1cb29259ee3a9f72。其 Matplotlib 自报构建标识 0.0+g800b734。已有 NumPy、Pillow、contourpy、kiwisolver、dateutil、six 与原生扩展。缺少 packaging、cycler、pyparsing、fontTools；构建补入锁定的纯 Python wheel 及随包许可证。其余包存在额外依赖缺口，例如 astropy 的 IERS 数据和 PyYAML，以及 statsmodels 的 formulaic。各扩展能否调用以运行测试为准。

首次启动由原版 AppDelegate 创建 Documents 和 Library、注册命令并设置 PYTHONHOME、PYTHONUSERBASE、PATH、VIMRUNTIME、NODE_PATH 和 Framework 路径。3.0/11 升级到 3.0/12 会执行原版缓存清理。Preview 1 已是 Python 3.13；更旧的 3.9 遗留迁移代码存在先移动再删除目录的风险。App Group 与 iCloud 都有可选分支。系统签名、真机升级、文件保留与后台恢复需要独立实测。

原版 SwiftTerm 原生粘贴和工具栏使用不同入口。本次统一接收已经读取的文本，经 SceneDelegate 确认及 bracketed paste 发送。历史重复的唯一根因尚未重现。收起键盘调用原生实现，实际终端可布局宽度扣除两侧各 10 pt；保留原生行列更新及 ios_setWindowSize。键盘视口不再显示旧终端快照；普通滚动历史保留。场景沿用同一个 TerminalView 和 Shell，上屏只注册一次边缘手势。源码路径及状态须与 Actions 运行日志、真机记录分别核对。
