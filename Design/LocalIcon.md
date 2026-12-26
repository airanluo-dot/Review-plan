# 本地打包的图标资源

权威设计源是 App/ReviewPlan.icon。完整 Xcode 构建直接从该目录生成图标。独立命令行工具没有图标编译器，因此这里保存同一份图标的 Assets.car 和 ReviewPlan.icns。资源来自本项目 3c396373 的 Xcode 27.2 构建，图标源与本次版本相同。这里不放可执行程序、课程资料或个人信息。

若改动图标，先在完整 Xcode 构建 Release，在浅色、深色及不同图标外观下确认，再从该应用的 Contents/Resources 取出这两个文件，核对内容后更新校验清单。命令行工具路径在图标源或资源与清单不符时停止，避免悄悄使用旧图标。

~~~sh
shasum -a 256 App/ReviewPlan.icon/icon.json App/ReviewPlan.icon/Assets/*.svg Design/LocalIcon/Assets.car Design/LocalIcon/ReviewPlan.icns > Design/LocalIcon/SHA256SUMS
python3 -B script/test_local_build.py
~~~
