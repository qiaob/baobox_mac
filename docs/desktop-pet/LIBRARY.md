# 桌面宠物 · 从 3D 素材库安装形象

> 2026-12-24。素材库是用户自己的公开仓库 [qiaob/3d-resources](https://github.com/qiaob/3d-resources)（[网页](https://qiaob.github.io/3d-resources/)），约 3900 个模型，其中 282 个生物和 21 个角色会动。
> 代码：`Logic/PetLibrary.swift`（认路径、查清单、挑动作，纯逻辑，进 `BaoboxTests`）· `PetLibraryStore`（下载安装）· `PetSettingsView` 的 `PetLibraryRows` · `GLTFMotionBounds.swift`（按动作取景）。
> 形象文件夹与 `pet.json` 的格式见 `PACKS.md`。

## 1. 怎么用

设置 → 桌面宠物 → 更多形象，最上面一行：输入框 +「下载」。认这些写法：

| 写法 | 例子 |
|---|---|
| 仓库里的路径 | `game/creatures/alpaca`（本机克隆里的完整路径也行） |
| 具体到文件 | `game/characters/ache/model/ChibiAChe.vrm` |
| GitHub 链接 | `https://github.com/qiaob/3d-resources/tree/main/game/creatures/alpaca`（blob / raw / jsDelivr 同样） |
| 素材网页链接 | `https://qiaob.github.io/3d-resources/#alpaca`、`characters.html#xiaoyu/base/Idle` |
| 编号 | `alpaca` |

别的仓库、别的网站一律不下载。装好直接换上；下面列出装好的，可删除。同一个再装一次就是更新。

## 2. 找模型

- 每次安装先取仓库的 `catalog.json`（4.5 MB，压缩后约 0.5 MB），在里面找，不猜文件名。只会下载清单里有的文件。
- **角色用 `.vrm`**：同名的 `.glb` 是没有动作的模型；`.vrm` 的动作由 App 生成（`VRM.md`）。
- 其余的要有 `animations` 才能装；道具、建筑，还有单独的动作库（`game/animations`），提示「不是会动的生物或角色」，不下载。
- 一个文件夹里有几个能装的（角色有动漫 / Q 版，人体白模有 8 个）：弹出来选一个。

## 3. 动作怎么对应

生物（和角色里的栗栗）播模型自带的动作；其他角色的文件里没有动作，用 App 自己的（走路是动捕，其余程序生成，见 `VRM.md`、`MOCAP.md`），素材库的 `game/animations` 暂时没用上。

写进 `pet.json` 的只有待机和走路，其余状态照 `PACKS.md` §4.1 按片段名猜。

- 待机：`idle`；没有就用清单里作者指定的默认动作（蝙蝠、蜜蜂是 `fly`）。不写的话加载器会按字母挑第一个，蝙蝠待机就成了攻击。
- 走路：`walk` → `move` / `crawl` / `slither` / `hop` / `fly_forward` / `swim` / `run` / `glide` / `fly`。39 个生物没有 `walk`、`run`，靠这个；食人花一个都没有，挪动时照样待机。

## 4. 下载与安装

- 依次试 `raw.githubusercontent.com` 和 jsDelivr，都跟 `main`。不校验哈希（清单里没有），靠 GLB 文件头里的总长度判断下载完整，再用 `GLTFLoader` 实际读一遍。
- 装在 `Pets/3dr-<编号>/`（`pet.json` + `model.glb` / `model.vrm`）。前缀是为了不和 `fox`、`panda` 这些现有形象撞名。
- 先写进隐藏的 `.download-…`，读得出来才整个换过去，失败时原来装的不受影响。
- 更新的正是眼前这个形象时，`selectCharacter(filesReplaced:)` 让它重新读文件（平常同一个形象不重读）。

## 5. 按动作取景

原来只看静止姿势的包围盒。生物里 31 个一播动作就出画面：会飞的整个身子抬高（蜜蜂抬高两倍多）、幽灵和元素漂着、史莱姆蹦得高、孔雀尾巴长。

- 读模型时抽一部分顶点（每个图元最多 600 个），每个片段取 8 帧算出实际外框，一个模型不到 1 毫秒（Release）。VRM 不算，仍按身高取景。
- **只对素材库装的形象生效**（`pet.json` 有 `library`）；内置、可下载、自制的照旧按静止姿势取景。
- 静止取景放得下的大小不变。放不下的（待机时离地 > 0.12、最高 > 1.28、最低 < −0.1、水平伸出 > 0.82，场景单位）改按待机和走路的外框缩放、居中。
- 这类形象每段动作各自落到地面：飞着的留一点离地，睡觉时落下来也还在画面里。换动作时 0.3 秒过渡。
- 相机略俯视，离镜头近的地方底边高一些：趴着睡、身子圆的按往前伸出多少抬高一点（最多 0.14），不然下巴被切掉。
- 来通知时跳得比画面还高的（史莱姆）不用那段跳跃，改成待机着由引擎蹦一下。

## 6. 已知限制

- 会飞的照样在地面上来回，不会真的飞起来；鱼也是在桌面上「游」。
- 极少数动作边缘仍会切掉一点：宝石甲虫的腿、宝箱怪走路时的底角、蜜蜂翅膀尖、海狮睡觉时滚开的球。
- 装了就停在当时那一版，不会自己更新。
- 仓库里移动或改名过的旧路径找不到，按提示检查路径。
