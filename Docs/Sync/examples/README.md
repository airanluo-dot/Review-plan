# 合成示例使用说明

`vault/` 是完整目标下的最小资料格式样例：外层 manifest、现有 content v1 三层目录、具有 module/block UUID 的 Markdown，以及一个普通 Git 附件和对应注册表。没有任何真实课堂、账户或凭据。

示例默认使用 hybrid 模式，但小附件仍存为普通 Git。首次创建用户资料库必须重新生成 vaultId 及全部新内容 UUID；不要把本示例原封不动复制为所有用户的正式身份。

`protocol-fixtures/` 为独立协议夹具，不能直接导入为真实云端事实：

- tombstone.json / restore.json：删除与恢复引用示例。它们的 commit OID 是显式测试值，被删除实体不在活动示例中。
- intake-claimed.json / intake-consumed.json：同一个到达项的领取与推广回执，两者不是两个新文件到达事件。
- lfs-original.txt / lfs.pointer：原件字节与其正确 SHA-256/长度；仅用于本地格式和完整性测试，未上传到 GitHub LFS。
- file-time.json 是正文模块原始修改时间的独立示例。原样例库未附带这个时间，可用于验证“时间待补”状态。
- asset-registry-lfs.json：对应这个合成对象的 registry 合同，不表示远端对象存在。

运行 `./script/test_sync_contracts.sh` 检查这些示例、服务 API 和两份由 Swift 实际写出的合成快照。私人记录示例位于 `personal/`，覆盖五类可分享记录。真实登录、GitHub 权限及外部 LFS 传输需要单独的沙盒环境，详见[复测说明](../Verification.md)。
