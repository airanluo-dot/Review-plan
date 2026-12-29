# 用 GitHub 同步 ReviewPlan

## 第一次登录

打开「设置 → GitHub 与同步」，点「登录 GitHub」。在系统浏览器的 [GitHub 设备授权页](https://github.com/login/device) 输入 ReviewPlan 显示的短码。只使用自己刚在这台 Mac 上请求的代码。确认应用名为 ReviewPlan，核对登录账号后完成授权。关闭浏览器不会撤销授权。在应用中点「取消」可停止当前请求。

如果列表为空，进入[安装并选择仓库](https://github.com/apps/reviewplan/installations/new)。推荐只选择用于学习资料的仓库。GitHub 组织可能要求管理员审批或 SSO。安装后返回 ReviewPlan，点「刷新授权」。在当前资料库按 ⌥⌘G，选择「连接仓库」，核对账号、仓库、分支、私人记录范围及合并预览，再确认。也可在个人账号创建私有资料仓库。

## 同步时间

直连模式只需 Mac 连到 GitHub。新建直连默认勾选自动同步。已有资料库原来的暂停、自动同步、私人记录和离线设置不变。启用自动同步后，前台停笔约 15 秒后合并上传，持续编辑约每分钟安排一次检查。前台约每分钟、后台约每四分钟、低电量时约每五分钟检查远端。启动、唤醒、切回前台或重新联网均会安排补查。条件请求复用 GitHub 返回的版本标记。服务器限流和退避时间优先。可按 ⇧⌘R 立即同步。

## 自定义服务与旧资料库

「高级设置」默认收起。原来使用认证服务的用户升级后继续使用原服务。需要切换时，先退出本机账号，再展开「高级设置」，关闭或打开「使用自定义认证服务」。重新开启时可以使用上一次保存的地址、客户端 ID 和应用标识。[服务部署说明](../../Service/SETUP.md)

资料库与 GitHub 用户编号、授权方式和原始连接对应。切换账号或服务不会把旧库的待传修改交给另一个账号。若已有库提示重新连接，请先切回原有服务和账号完成待传内容的核对。只有自定义服务可选接收服务器事件。直连不打开本地端口，也不需要安装公网隧道。

## 开发与验证

- 内置 [ReviewPlan GitHub App](https://github.com/apps/reviewplan) 的公开客户端 ID 和应用标识。用户令牌只能访问用户权限与应用安装范围的交集。[GitHub 安装与授权](https://docs.github.com/en/rest/apps/installations)
- 设备授权按 GitHub 返回的时间间隔轮询，遇到减速通知增加至少五秒。拒绝、过期、身份不匹配、取消和服务切换均不会覆盖原账号。凭据只存入本机钥匙串。首次授权与每次刷新后都核验 GitHub 的用户编号。[GitHub 设备授权](https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/generating-a-user-access-token-for-a-github-app#using-the-device-flow-to-generate-a-user-access-token)
- 已启用用户令牌过期。设备授权签发的凭据可用客户端 ID 和刷新令牌直接换取新凭据。若刷新结果不确定，应用要求重新登录。客户端不含 GitHub App 私钥或客户端密钥。[GitHub 令牌刷新](https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/refreshing-user-access-tokens)
- 退出本机账号会清除这台 Mac 的凭据。要彻底撤销 GitHub 授权，请在 [GitHub 应用设置](https://github.com/settings/applications) 操作。移除安装授权请进入[仓库访问管理](https://github.com/settings/installations)。
- 本机回归运行 ./script/test_sync.sh CloudAuth。公开接口可用性检查通过 REVIEWPLAN_CHECK_DEVICE_ENDPOINT=1 ./script/test_sync.sh CloudAuth --filter publicDeviceGrantAndFirstPendingResponse 执行。该项只验证发码和首次等待响应，不请求用户确认，不保存短码，不授予仓库权限。


0.2.0 的设备码倒计时结束后会遮住代码并停用复制和打开按钮。复制使用本机剪贴板并标为敏感内容。验证结束或设备码过期时，只在剪贴板代次仍是本次复制的情况下清除，不读取剪贴板，也不会清除之后复制的内容。设备授权只在 GitHub 官方设备页面输入。
