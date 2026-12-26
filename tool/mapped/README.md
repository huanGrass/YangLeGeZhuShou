# 完整地图的配对复测

这个目录只用于本地验证。助手在 `native/mapped/` 中运行搜索，加载编译进原生库的两个小模型。应用无需 Node.js、Python、训练数据或外部推理服务。

## 输入边界

- 开局必须给出完整的牌位坐标、盲堆标记和遮挡关系。变色模式还给出 24 个变色位置。每次决策检查模板仍然生效。闪电领奖后，在新画面上重新对应原模板，检查仍保留完整模板来源。
- 决策用当前和历史已见的牌面、底槽、移出区、公开计时、已消除数量和剩余道具。发牌编号、隐藏牌面、未揭开的闪电位置、完整牌池和游戏随机数只由模拟器持有。
- 同一次比较中，原建议与备选从相同的假设牌局开始。采样使用独立的本地序列。搜索生成的图案不会写回截图、牌局记忆或确认记录。变色牌三消后更新，撤回已经固定的牌不会使其重新变色。
- 只推荐当前可点的牌或仍能使用的道具。原有的底槽核对和精确小残局搜索仍然生效。重复画面可以复用同一局内的结果。

## 两项搜索怎样配合

`native/mapped/decision.hpp` 在每轮假设发牌中轮换四种后续打法。各打法对开牌、留槽和道具的重视程度不同。同一轮里的所有候选共用一种打法和一份假设发牌。普通、变色模式开头几步如果没有新信息，会对反复遇到的局面做更宽的搜索。闪电模式保留即将超时的闪电和第十张奖励的专门处理。

移出和复活都用完，剩余不超过 108 张且底槽已有 3 至 5 张时，`native/mapped/chains.hpp` 额外估计连续三消能力。还有洗牌时只在剩余不超过 81 张时启用。尚未领奖的闪电局和仍有多张牌会变色的局面不做静态连消估计。

搜索按遮挡关系合并共同的前置牌，也处理移出区的上下层。它根据道具情况向前看 7、9 或 11 组三消，牌不够时以清空为目标。每份样本只比较第一步的相对收益，算不完的分支不给任何一方加分。候选随后仍需通过多路线比较和实际底槽检查。

可单独运行下列 C++ 检查。它在完整的 36 和 108 牌位布局上，用逐张点击的穷举结果核对压缩搜索，包含移出区和跨越 64 个牌位的情况。

```powershell
zig c++ -std=c++17 -O2 tool/mapped/check_chains.cpp -o build/check_chains.exe
./build/check_chains.exe
```

## 在 Windows 上运行

需要支持 Worker 和 Node-API 的 Node.js、Zig、Python 3.10 以上，以及本地已有的完整布局和模拟器。普通规则模块需要导出 `Game`、`geometry`、`random`、`shuffle`。特殊规则需要额外提供导出 `GoldBoard` 和 `geometry` 的模块。游戏文件和私人牌局数据不随本工具分发。以下命令从项目根目录运行，输出路径必须尚未使用。

```powershell
New-Item -ItemType Directory -Path build/matched-check
zig c++ -target x86_64-windows-gnu -std=c++17 -O2 -s -shared tool/mapped/review_node.cpp -o build/matched-check/review.node

$base = 'dist/YangLeGeZhuShou-1.0.10-mapped-test-x64/data/flutter_assets/policy'
$worldModule = $env:TILE_WORLD_MODULE
if (!$worldModule) { throw 'Set TILE_WORLD_MODULE to the local special rules module.' }
$daily = @('--maps','build/winrate/maps.json','--keys','231,240,246,90013,276')
$special = @('--maps','build/advance/maps.json','--keys','c18,c25,g19,g264,g285','--world',$worldModule)
$deal = @('--count','128','--seed','108405779','--jobs','4')
$solver = @('--policy','policy','--addon','build/matched-check/review.node')
node tool/mapped/benchmark.mjs @daily @deal --policy $base --out build/matched-check/old-daily.json
node tool/mapped/benchmark.mjs @daily @deal @solver --out build/matched-check/new-daily.json
node tool/mapped/benchmark.mjs @special @deal --policy $base --out build/matched-check/old-special.json
node tool/mapped/benchmark.mjs @special @deal @solver --out build/matched-check/new-special.json
python tool/mapped/compare.py --pair A build/matched-check/old-daily.json build/matched-check/new-daily.json --pair A build/matched-check/old-special.json build/matched-check/new-special.json --out build/matched-check/result
```

运行前将环境变量 `TILE_WORLD_MODULE` 设为本机特殊规则模块的路径。普通规则默认取自 `experiments/math-policy/game.mjs`，可用 `--game` 指定其他本地路径。普通布局 JSON 是布局编号到按遮挡顺序排列的坐标数组的映射。坐标单位是牌宽的八分之一，第四项为 2 时表示盲堆。特殊布局 JSON 的每项包含 `slots`、`base`、`free`。其中只有几何和公开的变色位置用于建立建议器模板。

以上示例使用第一批开局。第二批将种子改成 `165774409` 并更换输出文件名。合并前版本也包含原生搜索，复测该对照组时应同时指定其脚本目录和用对应源码编译的 `--addon`。每个批次用两次 `--pair` 分别传入普通和特殊模式文件。额外布局 35、40 使用独立种子 `430706935`，单独统计。

旧版仅使用脚本。新版的 Node 适配器和应用的 QuickJS 入口共用同一个 C++ 搜索器。建议每次更改原生代码后重新编译适配器和应用库。如果要核对打包结果，把 `$solver` 中的策略目录换成包内 `data/flutter_assets/policy`，再用少量完整对局保存每一步公开观察，在 Flutter 工程中复核。

```powershell
$package = 'dist/YangLeGeZhuShou-1.0.10-mapped-search-test-x64'
$solver[1] = "$package/data/flutter_assets/policy"
$tilesDll = "$package/tiles.dll"
node tool/mapped/benchmark.mjs @daily @solver --count 2 --seed 8430923 --frames --out build/matched-check/daily-frames.json
node tool/mapped/benchmark.mjs @special @solver --count 2 --seed 8430923 --frames --out build/matched-check/special-frames.json
$env:TILE_LIBRARY = (Resolve-Path $tilesDll).Path
dart --packages=.dart_tool/package_config.json tool/mapped/verify.dart ($solver[1]) build/matched-check/daily-frames.json build/matched-check/special-frames.json
```

其中 `$tilesDll` 指向与上述脚本配套的 `tiles.dll`。回放器逐局新建运行时，每帧只给出该步的公开输入，逐步核对选牌、道具以及停推。耗时包含策略运行和消息转换，未包含图像识别。完整帧文件较大，不建议对大样本开启。

## 统计口径

一局从空底槽开始，移出、复活、洗牌、撤回各可用一次。普通模式将 15 种图案按三张一组均衡分配。特殊模式使用对应规则的牌池。各局按可见顶牌和可关联的露角牌推进。底槽、移出区、洗牌、撤回、变色和闪电奖励均随实际所选动作更新。剩余为零计胜，无法继续给出建议计负。非法动作、模板丢失或数量不符会中止测试。

`compare.py` 逐一核对布局和发牌编号，拒绝重复开局和缺失配对。它分别记录两版的领奖时点与清除张数。净增胜局为败转胜减去胜转败，胜率差用百分点表示。近似 95% 区间用同局胜负差在各布局内的样本方差计算。总体按开局数加权，区间只说明这些固定布局下的发牌波动。截图识别、手动点击、设备耗时和新地图差异均会影响实战。

## 权重

`weights.inc` 是可直接编译的模型。第一个网络比较候选动作的相对收益，用于分配模拟次数。第二个网络估计推演终点的通关机会、失败残余和无需新道具的延续能力。数据来自完整布局的本地模拟和同一公开状态下成对的假设走法。训练和调参用局不计入最终配对复测。

如有训练端导出的两份小端 float32 参数文件，可用 NumPy 运行 `python tool/mapped/pack.py --rank rank.bin --outcome outcome.bin --out native/mapped/weights.inc`。输入标准化已折入首层，导出时合并预测头，各层独立缩放为有符号 16 位常量。打包程序只做转换，运行助手和复测已有模型均无需重新训练。
