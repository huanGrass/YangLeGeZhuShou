# 羊了个助手图标

![小羊与四角箭头](../assets/app_icon.png)

[原始设计](tile-snapshot.png)是 1254 × 1254 像素的透明 PNG。图标采用 D 原版。小羊居中，四段金线在四角留出空隙，金色箭头指向小羊，呼应选牌提示。

## 平台资源

在 Windows 上从项目根目录运行 `./tool/build-icons.ps1`，使用系统自带的 WPF 图像编码器生成以下文件。正常编译应用时可以直接使用仓库中的资源。

| 用途 | 路径 |
| --- | --- |
| Windows 程序和窗口 | [多尺寸 ICO](../windows/runner/resources/tile_snapshot.ico) |
| Flutter 首页 | [160 像素 PNG](../assets/app_icon.png) |
| 安卓桌面自适应图标与悬浮球 | [288 像素 PNG](../android/app/src/main/res/drawable-nodpi/tile_art.png) |
| 旧版安卓桌面 | `android/app/src/main/res/mipmap-*/ic_tile.png`，共五档分辨率 |

安卓主题图标和共享通知使用单独维护的[单色矢量图](../android/app/src/main/res/drawable/tile_mono.xml)。悬浮球在暂停识别时显示双竖线。

## 设计记录

彩色图标使用 image_gen 在四角箭头版小羊的基础上生成，保留透明背景。打包时直接使用上面的 PNG，下面记录最后一次编辑的提示词。

> Make a precise minimal edit to the supplied 3D green app icon. The only new design element is ONE gold selection frame. Keep the original icon's layout, shapes and charm. Preserve the exact fluffy sheep with puffy ivory wool, dark emerald face, peach ears, upturned eyes looking to the right, and tiny curved smile. Keep the same straight-on glossy emerald rounded-square icon base with beveled edges, same scale and same studio lighting. Keep all FOUR chunky golden arrows and their orientation: upper-left pointing down-right ↘, upper-right pointing down-left ↙, bottom-left pointing up-right ↗, bottom-right pointing up-left ↖. Keep the arrows legible as separate gold shapes pointing towards the sheep, with green gaps for contrast. The new frame uses the same sunny gold and subtle amber shading as the existing arrows, with a gentle specular highlight on its rounded raised top. Restrained and graphic enough to read at small sizes. Square canvas, one single finished app icon, tiny margin, transparent ONLY outside the rounded app base like the source. No text, no letters, no star, no sparkle, no additional symbols, no second line, no decorations, no glow, no drop shadow outside the app tile.
>
> Frame the sheep with a broken gold square. Its FOUR CORNERS are each OPEN for the existing four gold arrows, which act as the corner pieces. The new frame consists of exactly FOUR slim straight golden rails with softly rounded ends: a horizontal gold bar above the sheep centered between the two upper arrows, an identical horizontal gold bar below the sheep centered between the two lower arrows, one vertical gold bar to the left of the sheep between the two left arrows and one vertical gold bar to the right of the sheep between the two right arrows. The rails are parallel with the sides of the icon. Each bar is about 41% of icon width in length and 2.6% thick, centered on its side, inset 14% of icon width from the outer edge. Leave equal and definite little green gaps before each arrow and between the rails and the sheep. Together the four arrows and four straight rails look like a single neat selection frame around the sheep. The arrows are the most noticeable gold components. Keep the original green outer edge entirely green with NO gold rim.
