# Ivory

在 Mac 上看双手示范，用自己的琴逐句练习。Ivory 把 3D 键盘、指法、音名、踏板和读谱放在同一个演奏时间轴上。可以从找中央 C 开始，也可以直接打开自己的乐谱。

## 运行

需要 Apple 芯片 Mac、macOS 14 或更高版本，以及包含 Swift、macOS SDK 和命令行工具的 Xcode。在项目根目录执行

```sh
./script/build_and_run.sh
```

脚本使用 Swift、Clang 和系统框架，在当前目录生成本地签名的 `Ivory.app` 并打开。只构建可加 `--build`。无须安装 GarageBand、注册账号或下载音频模型。第一次可以打开「课程」，从找到中央 C 开始。

## 从一首曲子开始

| 操作 | 效果 |
| --- | --- |
| ⌘O，或拖入 MIDI、MusicXML、MXL | 在琴台打开自己的谱 |
| ⌘F | 查找本机现成谱和在线乐谱，支持中文、拼音和作品号 |
| ⇧⌘F | 搜索 POP909，可用歌名、歌手、拼音首字母或编号 |
| 点击「练习」或按回车 | 从所选谱的练习乐句开始，等你弹对再继续 |
| 点击练习旁的播放键 | 听整曲示范，空格暂停或继续 |
| 练这句 / 选句 | 从播放位置练起，或直接选一段。点 × 离开分句练习 |
| 点击左上角曲名 | 查看当前乐曲、导出改编 MIDI，或回到最近打开的文件 |
| ⌘L / ⌘R | 循环当前乐句 / 查看练习记录 |

「找谱」每首默认只显示一份推荐谱。匹配到本机分轨谱时，Ivory 会比较旋律、起音、伴奏、双手跨度和踏板。点「其他版本」可比较同一首的不同弹法。当修订谱比同目录里的和弦伴奏谱多一次落键，且其余起音和音高一致时，展开后会显示这次落键的位置。切换显示名称不影响原文件或已保存的练习进度。

导入歌曲会自动比对本机分轨谱。内置个人包可用歌名筛选候选谱，实际匹配还要核对录音与曲谱的音高和节奏。没有匹配时才尝试从录音估谱。歌曲分析依赖本机模型，直接打开 MIDI 和 MusicXML 无需估谱。

[个人谱库说明](SheetMusic/README.md)介绍关联文件夹、单个分轨 MIDI 和 ZIP 的方式。仓库提供 POP909 的 909 条曲目信息，实际练习需要有对应乐谱。「古典」有 168 份内置历史版乐谱。搜索「坦诉」即可离线练习，其他在线谱需首次下载。份数包含单独乐章与同曲版本。

## 练琴

[课程与教学依据](Teaching.md)介绍七个阶段、33 节短课和 9 个曲目选项。琴台左下角可直接选示范、等我弹、跟弹或背奏。在同一句内切换左右手时保留选段。分手示范只听所选手，跟弹时由 Ivory 弹另一只手。阶段末的独奏检验需要完整弹完一遍。速度和踏板会影响结果。

打开「课程」里的「左手伴奏」，用同一条旋律比较不同的低音、和弦和节奏。导入单旋律谱后，选「试配左手」，指定大调和旋律音，再逐个试听候选和弦。

听到想练的地方，点「练这句」从当前句开始。点「选句」可以查看其他乐句，展开或收起列表不会中断播放。进入练习后，金色的乐句编号表示当前选段。左右箭头换句，保留手别、模式和速度。点 × 退出分句，在当前位置暂停，恢复进入前的模式和速度。

琴台顶部可直接打开练习记录、输入、音轨与编排、视角与提示，切换 88 键全景和专注模式。点右下角的喇叭图标，在「钢琴音源」里切换音色。

## 本机数据与可选资源

- 搜索框默认查询本地索引。点击「联网查找」会将查询词发送给 Mutopia，点选在线谱时才请求文件。已下载的谱保存在 `~/Library/Application Support/Ivory/OnlineScores-v1/`。
- 练习支持 MIDI 键盘。主动开启「听琴」时，麦克风识别在本机处理。估谱与乐谱检索相互独立，音频分析需要[额外的本地模型与运行环境](Resources/Piano-Models.txt)。
- 公开源码与本机共用 Blender Studio 的写实手部网格、Ivory 蒙皮与动作求解器。钢琴可以使用本机音色库或内置弦振合成。可选的 C5、Model B 采样库、Core ML 模型和个人练习文件均未随仓库分发。Apple 音色只从本机读取。

## 开发与验证

SwiftUI 界面在 `Views`，课程和练习状态在 `Stores`，指法、踏板与乐句在 `Models`，导入、选谱和音频引擎在 `Services`，Metal 场景与手部运动在 `Stage`。

```sh
export IVORY_TASK="ivory-search-practice-$$"
./script/build_and_run.sh --scores
IVORY_COACH_DEBUG=1 ./script/build_and_run.sh --coach
./script/build_and_run.sh --verify
./script/build_and_run.sh --clean
```

前两项可使用合成测试数据离线运行，覆盖乐谱解码、版本选择、逐句跟练和 Metal 渲染。若存在本机参考谱，会额外检查这些文件。验证启动需要图形会话和可用音频设备。构建中间文件按项目路径与任务隔离在 `~/Library/Caches/CodexBuilds.noindex/`，清理命令保留应用与构建回执。部分扩展实验需要另行准备的录音、采样或模型。

## 资料来源

乐谱目录与统计数据各自保留来源和许可。部分资料限非商业使用。

- [POP909 目录](Resources/POP909-Source.txt) · [Mutopia 历史版本](Resources/Mutopia-Source.md) · [ASAP 目录](Resources/ASAP-Source.md)
- [演奏统计](Resources/Pianist-Source.txt) · [PianoVAM 手部运动统计](Resources/PianoVAM-Source.txt) · [FürElise 姿态统计](Resources/Poise-Source.txt)
- [Basic Pitch 可选模型](Resources/BasicPitch-Source.txt) · [手部模型与生成方法](Resources/HandSource.txt)
